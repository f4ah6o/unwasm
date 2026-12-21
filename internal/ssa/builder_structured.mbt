///|
/// Phase 3: 構造化制御（block / loop / if / br / br_if / br_table）の Builder API。
///
/// 契約: docs/ssa/design.md §4.1/§4.2/§5.3-5.5。このファイルの API は
/// 「イベント列」形式（Wasm AST の入れ子 walker から直接呼べる）である:
///
/// - `block(params, results)` / `loop(params, results)`: 入口引数（スタック）と
///   現在の状態値を領域へ束縛して領域を開始する。params/results は Wasm の
///   ブロック型（多値可）。
/// - `if_(params, results)`: `cond`（i32）と入口引数をスタックから消費して
///   then 領域を開始する。
/// - `else_()`: then 領域を閉じ、else 領域を開始する（同じ params 型列・新しい
///   `param_values`・開始時点の状態写像から）。
/// - `end_block()` / `end_loop()` / `end_if()`: 領域を閉じ、未終端なら現在の
///   スタック + 現在の状態値で `Yield` を合成する。`else_` を呼ばずに
///   `end_if` を呼ぶと pass-through の空 else 領域を合成する。
/// - `br(depth)` / `br_if(depth)` / `br_table(depths)`: Wasm のブロック深さ。
///   `depth == 領域数` は関数ラベル（無条件 br は `Return`、br_if/br_table は
///   `BranchTarget::Function`）。分岐引数は「ターゲットの Wasm 型列 ++ 現在の
///   状態値列」で、状態値は Builder が自動で付加する。
///
/// 到達不能の伝播（design §5.5）:
/// - 領域の終端が `Yield` / 自己 Block・If ラベルへの脱出なら親は到達可能。
/// - Loop は正常終了（`Yield`）経路がある場合のみ親が到達可能。
/// - `Return` / `Unreachable` / 外側ラベル / 自己 Loop（continue）は親へ伝播しない。
/// - `if` は両枝とも到達不能なら親も到達不能。
/// 到達不能になった親領域は `is_terminated()` が true になり、以降の命令を
/// 構築できない（呼ぶと E_SSA_BUILD_AFTER_TERMINATOR）。`end_*` は到達不能でも
/// 正常に閉じられ、未終端なら `Terminator::Unreachable` を合成する。

///|
/// Builder の構造化制御フレームの種別（Builder 内部用）。
#derive(Eq, Debug)
pub(all) enum BuilderRegionKind {
  BlockRegion
  LoopRegion
  IfRegion
  TryRegion
}

///|
/// Builder の構造化制御フレーム（Builder 内部状態。公開 API ではない）。
///
/// 親領域の構築状態（stack/ops/term/state/unreachable）を退避し、子領域の
/// 構築状態を Builder 本体が保持する。If の then 領域は `else_` で確定して
/// `then_region` に保存し、else 領域を構築する。
pub(all) struct BuilderFrame {
  kind : BuilderRegionKind
  label : LabelId
  pos : Int32
  cond : ValueId?
  entry : Array[ValueId]
  params : Array[SType]
  mut param_values : Array[ValueId]
  results : Array[SType]
  value_param_count : Int32
  value_result_count : Int32
  saved_stack : Array[ValueId]
  saved_ops : Array[Op]
  saved_term : Terminator?
  saved_state : Array[ValueId]
  saved_unreachable : Bool
  mut then_region : Region?
  mut then_reachable : Bool
  mut else_started : Bool
  mut eh_active : Bool
  mut eh_in_catch : Bool
  mut try_region : Region?
  mut try_reachable : Bool
  try_catches : Array[LegacyCatchRegion]
  mut try_catch_tag : Int32?
  mut try_catch_payload : Array[SType]
  mut try_catch_params : Array[SType]
  mut try_catch_param_values : Array[ValueId]
  mut try_catch_started : Bool
}

///|
/// mutable_locals の型列（昇順）。範囲外は finish の BadLocal で表面化するため
/// ここでは I32 を仮置きする。
fn Builder::mutable_state_types(self : Builder) -> Array[SType] {
  let out : Array[SType] = []
  for idx in self.mutable_locals {
    match self.local_type(idx) {
      Some(ty) => out.push(ty)
      None => out.push(I32)
    }
  }
  out
}

///|
/// 現在の状態写像値（mutable_locals 昇順）。
fn Builder::region_state_values(self : Builder) -> Array[ValueId] {
  let out : Array[ValueId] = []
  for idx in self.mutable_locals {
    if idx >= 0 && idx < self.state.length() {
      out.push(self.state[idx])
    } else {
      out.push({ index: -1, })
    }
  }
  out
}

///|
/// 型列に対応する新しい ValueId を払い出す。
fn Builder::fresh_values(
  self : Builder,
  types : Array[SType],
) -> Array[ValueId] {
  let out : Array[ValueId] = []
  for ty in types {
    out.push(self.fresh(ty))
  }
  out
}

///|
/// 領域の params 型列 = Wasm ブロック引数 ++ 状態引数、および対応する
/// `param_values`（新規 ValueId）を作る。
fn Builder::make_region_params(
  self : Builder,
  wasm_params : Array[SType],
) -> (Array[SType], Array[ValueId]) {
  let params : Array[SType] = []
  for ty in wasm_params {
    params.push(ty)
  }
  for ty in self.mutable_state_types() {
    params.push(ty)
  }
  let param_values = self.fresh_values(params)
  (params, param_values)
}

///|
/// 領域の results 型列 = Wasm ブロック結果 ++ 状態結果。
fn Builder::make_region_results(
  self : Builder,
  wasm_results : Array[SType],
) -> Array[SType] {
  let results : Array[SType] = []
  for ty in wasm_results {
    results.push(ty)
  }
  for ty in self.mutable_state_types() {
    results.push(ty)
  }
  results
}

///|
/// 領域に入るときの子のオペランドスタック（Wasm ブロック引数を積んだ状態）と
/// 子の状態写像（可変 local は領域の状態引数へ束縛、不変 local は親を引き継ぐ）。
fn Builder::make_child_stack_state(
  self : Builder,
  param_values : Array[ValueId],
  value_param_count : Int32,
) -> (Array[ValueId], Array[ValueId]) {
  let child_state = self.state.copy()
  for i, idx in self.mutable_locals {
    let pos = value_param_count + i
    if idx >= 0 &&
      idx < child_state.length() &&
      pos >= 0 &&
      pos < param_values.length() {
      child_state[idx] = param_values[pos]
    }
  }
  let child_stack : Array[ValueId] = []
  for i = 0; i < value_param_count && i < param_values.length(); i = i + 1 {
    child_stack.push(param_values[i])
  }
  (child_stack, child_state)
}

///|
/// 型付きリストをスタックから順番どおりに pop する（末尾が最後の要素）。
fn Builder::pop_typed_list(
  self : Builder,
  types : Array[SType],
) -> Array[ValueId] raise BuildError {
  let n = types.length()
  if self.stack.length() < n {
    raise build_err(
      StackUnderflow,
      "operand stack underflow: \{n} value(s) required",
    )
  }
  let popped : Array[ValueId] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    popped.push(self.pop_typed(types[n - 1 - i]))
  }
  let out : Array[ValueId] = Array(capacity=n)
  for i = n - 1; i >= 0; i = i - 1 {
    out.push(popped[i])
  }
  out
}

///|
/// 型付きリストをスタックから消費せずに検査する（br_if の非分岐継続用）。
fn Builder::peek_typed_list(
  self : Builder,
  types : Array[SType],
) -> Array[ValueId] raise BuildError {
  let n = types.length()
  if self.stack.length() < n {
    raise build_err(
      StackUnderflow,
      "operand stack underflow: \{n} branch argument(s) required",
    )
  }
  let base = self.stack.length() - n
  let out : Array[ValueId] = Array(capacity=n)
  for i = 0; i < n; i = i + 1 {
    let v = self.stack[base + i]
    if self.values[v.index] != types[i] {
      raise build_err(
        TypeMismatch,
        "branch argument type mismatch: value \{v.index} has type \{type_name(self.values[v.index])}, expected \{type_name(types[i])}",
      )
    }
    out.push(v)
  }
  out
}

///|
/// 分岐引数の末尾に現在の状態値列を付加する（design §4.2）。
fn Builder::append_current_state(
  self : Builder,
  vals : Array[ValueId],
) -> Array[ValueId] {
  let out : Array[ValueId] = []
  for v in vals {
    out.push(v)
  }
  for v in self.region_state_values() {
    out.push(v)
  }
  out
}

///|
fn Builder::frame_for_label(self : Builder, label : LabelId) -> BuilderFrame? {
  let mut i = self.frames.length() - 1
  while i >= 0 {
    let frame = self.frames[i]
    if frame.label.index == label.index {
      return Some(frame)
    }
    i = i - 1
  }
  None
}

///|
/// 分岐ターゲットの Wasm 型列（状態部分を除く）。
/// Loop は params、Block/If は results（design §4.2/§6.1.8）。
fn frame_wasm_types(frame : BuilderFrame) -> Array[SType] {
  match frame.kind {
    LoopRegion => slice_types(frame.params, frame.value_param_count)
    BlockRegion | IfRegion | TryRegion =>
      slice_types(frame.results, frame.value_result_count)
  }
}

///|
fn Builder::target_wasm_types(
  self : Builder,
  target : BranchTarget,
) -> Array[SType] {
  match target {
    Function => self.results
    Label(label) =>
      match self.frame_for_label(label) {
        Some(frame) => frame_wasm_types(frame)
        None => []
      }
  }
}

///|
/// 領域終端が親の後続を到達可能にするか（design §5.5 の伝播表）。
/// - Yield: 到達可能
/// - Block/If: その領域のラベルへの脱出分岐が（子孫の BrIf/BrTable を含めて）
///   存在すれば到達可能。`escaped` は領域構築中に mark_escaped が立てる。
/// - Loop: 正常終了（Yield）の経路がある場合のみ到達可能。自己ラベルへの
///   分岐は continue なので脱出ではない。
fn region_term_reaches_parent(
  kind : BuilderRegionKind,
  escaped : Bool,
  term : Terminator,
) -> Bool {
  match term {
    Yield(_) => true
    _ =>
      match kind {
        LoopRegion => false
        BlockRegion | IfRegion | TryRegion => escaped
      }
  }
}

///|
/// 分岐ターゲットが Block/If のラベルなら、その領域の escaped フラグを立てる
/// （祖先の領域でもよい。子孫からの脱出はその領域の正常出口になる）。
fn Builder::mark_escaped(self : Builder, target : BranchTarget) -> Unit {
  match target {
    Function => ()
    Label(label) => {
      let mut i = 0
      while i < self.frames.length() {
        let frame = self.frames[i]
        if frame.label.index == label.index {
          if !(frame.kind is LoopRegion) {
            self.escaped[i] = true
          }
          return
        }
        i = i + 1
      }
    }
  }
}

///|
/// 領域を開始する共通処理。入口引数（Wasm params）をスタックから消費し、
/// 現在の状態値を状態引数として束縛する。
fn Builder::start_region(
  self : Builder,
  kind : BuilderRegionKind,
  pos : Int32,
  cond : ValueId?,
  wasm_params : Array[SType],
  wasm_results : Array[SType],
) -> Unit raise BuildError {
  let entry_wasm = self.pop_typed_list(wasm_params)
  let state_vals = self.region_state_values()
  let entry : Array[ValueId] = []
  for v in entry_wasm {
    entry.push(v)
  }
  for v in state_vals {
    entry.push(v)
  }
  let (params, param_values) = self.make_region_params(wasm_params)
  let results = self.make_region_results(wasm_results)
  let (child_stack, child_state) = self.make_child_stack_state(
    param_values,
    wasm_params.length(),
  )
  let label : LabelId = { index: self.next_label, }
  self.next_label += 1
  let frame : BuilderFrame = {
    kind,
    label,
    pos,
    cond,
    entry,
    params,
    param_values,
    results,
    value_param_count: wasm_params.length(),
    value_result_count: wasm_results.length(),
    saved_stack: self.stack,
    saved_ops: self.ops,
    saved_term: self.term,
    saved_state: self.state,
    saved_unreachable: self.rest_unreachable,
    then_region: None,
    then_reachable: false,
    else_started: false,
    eh_active: kind == TryRegion,
    eh_in_catch: false,
    try_region: None,
    try_reachable: false,
    try_catches: [],
    try_catch_tag: None,
    try_catch_payload: [],
    try_catch_params: [],
    try_catch_param_values: [],
    try_catch_started: false,
  }
  self.frames.push(frame)
  self.escaped.push(false)
  self.stack = child_stack
  self.ops = []
  self.term = None
  self.rest_unreachable = false
  self.state = child_state
}

///|
/// `block` の領域を開始する（design §5.3）。入口引数（Wasm ブロック引数）を
/// スタックから消費し、現在の状態値を状態引数として束縛する。
pub fn Builder::block(
  self : Builder,
  params : Array[SType],
  results : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  self.start_region(BlockRegion, pos, None, params, results)
}

///|
/// `loop` の領域を開始する（design §5.3）。自己ラベルへの分岐は continue。
pub fn Builder::loop_(
  self : Builder,
  params : Array[SType],
  results : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  self.start_region(LoopRegion, pos, None, params, results)
}

///|
/// `if` の then 領域を開始する（design §5.3）。スタックから cond（i32）を pop し、
/// その後でブロック引数を pop する。
pub fn Builder::if_(
  self : Builder,
  params : Array[SType],
  results : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let cond = self.pop_typed(I32)
  self.start_region(IfRegion, pos, Some(cond), params, results)
}

///|
fn Builder::checked_frame(
  self : Builder,
  expected : BuilderRegionKind,
  what : String,
) -> BuilderFrame raise BuildError {
  if self.frames.length() == 0 {
    raise build_err(BadRegion, "\{what}: no open region")
  }
  let frame = self.frames[self.frames.length() - 1]
  if frame.kind != expected {
    raise build_err(BadRegion, "\{what}: open region kind mismatch")
  }
  frame
}

///|
/// 子領域の終端を確定する。未終端なら現在のスタック + 現在の状態値で Yield、
/// 到達不能なら Unreachable。閉じた領域の結果と、親の後続が到達可能かを返す。
fn Builder::finalize_region(
  self : Builder,
  frame : BuilderFrame,
) -> (Region, Bool) raise BuildError {
  let term = match self.term {
    Some(t) => t
    None =>
      if self.rest_unreachable {
        Unreachable
      } else {
        let wasm_results = slice_types(frame.results, frame.value_result_count)
        let vals = self.pop_typed_list(wasm_results)
        if frame.kind == TryRegion && self.stack.length() > 0 {
          raise build_err(
            TypeMismatch,
            "type mismatch: values remaining on stack at end of try (expected \{wasm_results.length()} result(s), found \{wasm_results.length() + self.stack.length()})",
          )
        }
        Yield(self.append_current_state(vals))
      }
  }
  let escaped = self.escaped[self.escaped.length() - 1]
  let reachable = region_term_reaches_parent(frame.kind, escaped, term)
  let region : Region = {
    label: Some(frame.label),
    params: frame.params,
    param_values: frame.param_values,
    results: frame.results,
    value_param_count: frame.value_param_count,
    value_result_count: frame.value_result_count,
    ops: self.ops,
    term,
  }
  (region, reachable)
}

///|
/// 親領域の構築状態へ戻る。
fn Builder::restore_parent(self : Builder, frame : BuilderFrame) -> Unit {
  let _ = self.frames.pop()
  let _ = self.escaped.pop()
  self.stack = frame.saved_stack
  self.ops = frame.saved_ops
  self.term = frame.saved_term
  self.state = frame.saved_state
  self.rest_unreachable = frame.saved_unreachable
}

///|
/// 構造 op の出力（領域 results の新しい ValueId）を親のスタック/状態写像へ反映し、
/// 到達不能を伝播する。`out` 自体は呼び出し側が OpKind に埋め込む。
fn Builder::apply_region_out(
  self : Builder,
  frame : BuilderFrame,
  out : Array[ValueId],
  reachable : Bool,
) -> Unit {
  for i = 0; i < frame.value_result_count && i < out.length(); i = i + 1 {
    self.stack.push(out[i])
  }
  for i, idx in self.mutable_locals {
    let pos = frame.value_result_count + i
    if idx >= 0 && idx < self.state.length() && pos >= 0 && pos < out.length() {
      self.state[idx] = out[pos]
    }
  }
  if !reachable {
    self.rest_unreachable = true
  }
}

///|
/// then 領域を閉じ、else 領域を開始する。else 領域の params は then と同じ型列で、
/// `param_values` は新しく採番し、状態写像は if 開始時点の状態引数から始める。
pub fn Builder::else_(self : Builder) -> Unit raise BuildError {
  let frame = self.checked_frame(IfRegion, "else")
  if frame.else_started {
    raise build_err(BadRegion, "else: duplicated else for the same if")
  }
  let (then_region, then_reachable) = self.finalize_region(frame)
  let wasm_params = slice_types(frame.params, frame.value_param_count)
  let (_params, param_values) = self.make_region_params(wasm_params)
  let (child_stack, child_state) = self.make_child_stack_state(
    param_values,
    frame.value_param_count,
  )
  let idx = self.frames.length() - 1
  let updated = self.frames[idx]
  updated.then_region = Some(then_region)
  updated.then_reachable = then_reachable
  updated.param_values = param_values
  updated.else_started = true
  self.frames[idx] = updated
  self.stack = child_stack
  self.ops = []
  self.term = None
  self.rest_unreachable = false
  self.state = child_state
}

///|
/// else 省略時に合成する pass-through 領域。Wasm の if は else 省略時
/// params == results を要求するため、領域引数をそのまま結果として返す。
fn Builder::make_pass_through_else(
  self : Builder,
  frame : BuilderFrame,
) -> (Region, Bool) raise BuildError {
  if frame.value_param_count != frame.value_result_count {
    raise build_err(
      BadRegion,
      "if without else: block params arity \{frame.value_param_count} != results arity \{frame.value_result_count}",
    )
  }
  let wasm_params = slice_types(frame.params, frame.value_param_count)
  let wasm_results = slice_types(frame.results, frame.value_result_count)
  if !type_lists_equal(wasm_params, wasm_results) {
    raise build_err(
      BadRegion,
      "if without else: block params types must equal results types",
    )
  }
  let (params, param_values) = self.make_region_params(wasm_params)
  let results = self.make_region_results(wasm_results)
  // params と results は Wasm 部分の型が一致するので、param_values の並びが
  // そのまま results（Wasm ++ 状態）の並びになる。
  let region : Region = {
    label: Some(frame.label),
    params,
    param_values,
    results,
    value_param_count: frame.value_param_count,
    value_result_count: frame.value_result_count,
    ops: [],
    term: Yield(param_values.copy()),
  }
  (region, true)
}

///|
/// `block` 領域を閉じ、`OpKind::Block` を親へ追加する。
pub fn Builder::end_block(self : Builder) -> Unit raise BuildError {
  let frame = self.checked_frame(BlockRegion, "end_block")
  let (region, reachable) = self.finalize_region(frame)
  self.restore_parent(frame)
  let out = self.fresh_values(frame.results)
  self.ops.push({ pos: frame.pos, kind: Block(frame.entry, region, out), })
  self.apply_region_out(frame, out, reachable)
}

///|
/// `loop` 領域を閉じ、`OpKind::Loop` を親へ追加する。
pub fn Builder::end_loop(self : Builder) -> Unit raise BuildError {
  let frame = self.checked_frame(LoopRegion, "end_loop")
  let (region, reachable) = self.finalize_region(frame)
  self.restore_parent(frame)
  let out = self.fresh_values(frame.results)
  self.ops.push({ pos: frame.pos, kind: Loop(frame.entry, region, out), })
  self.apply_region_out(frame, out, reachable)
}

///|
/// `if` 領域を閉じ、`OpKind::If` を親へ追加する。`else_` が呼ばれていなければ
/// pass-through の空 else 領域を合成する。
pub fn Builder::end_if(self : Builder) -> Unit raise BuildError {
  let frame = self.checked_frame(IfRegion, "end_if")
  let cand = match frame.cond {
    Some(c) => c
    None => raise build_err(BadRegion, "end_if: if frame has no condition")
  }
  if frame.else_started {
    let (else_region, else_reachable) = self.finalize_region(frame)
    let then_region = match frame.then_region {
      Some(r) => r
      None => raise build_err(BadRegion, "end_if: missing then region")
    }
    let then_reachable = frame.then_reachable
    self.restore_parent(frame)
    let out = self.fresh_values(frame.results)
    self.ops.push({
      pos: frame.pos,
      kind: If(cand, frame.entry, then_region, else_region, out),
    })
    self.apply_region_out(frame, out, then_reachable || else_reachable)
  } else {
    let (then_region, then_reachable) = self.finalize_region(frame)
    self.restore_parent(frame)
    let (else_region, else_reachable) = self.make_pass_through_else(frame)
    let out = self.fresh_values(frame.results)
    self.ops.push({
      pos: frame.pos,
      kind: If(cand, frame.entry, then_region, else_region, out),
    })
    self.apply_region_out(frame, out, then_reachable || else_reachable)
  }
}

///|
/// `br`（無条件分岐）。`depth == 領域数` は関数ラベルで `Terminator::Return`。
/// それ以外はターゲット領域への `Terminator::Br`（引数 = Wasm 型列 ++ 状態値列）。
pub fn Builder::br(self : Builder, depth : Int32) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  let n = self.frames.length()
  if depth < 0 || depth > n {
    raise build_err(
      BadBranch,
      "br depth \{depth} out of range (enclosing blocks = \{n})",
    )
  }
  if depth == n {
    self.term = Some(Return(self.pop_results()))
    return
  }
  let frame = self.frames[n - 1 - depth]
  let wasm_types = frame_wasm_types(frame)
  let vals = self.pop_typed_list(wasm_types)
  self.mark_escaped(Label(frame.label))
  self.term = Some(Br(frame.label, self.append_current_state(vals)))
}

///|
/// `br_if`（条件付き分岐）。`cond` を pop し、分岐引数はスタックに残す
/// （非分岐継続は同じ値を再利用する）。`depth == 領域数` は
/// `BranchTarget::Function`（条件付き return）。
pub fn Builder::br_if(self : Builder, depth : Int32) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  let cond = self.pop_typed(I32)
  let n = self.frames.length()
  if depth < 0 || depth > n {
    raise build_err(
      BadBranch,
      "br_if depth \{depth} out of range (enclosing blocks = \{n})",
    )
  }
  let target = if depth == n {
    BranchTarget::Function
  } else {
    BranchTarget::Label(self.frames[n - 1 - depth].label)
  }
  self.mark_escaped(target)
  let wasm_types = match target {
    Function => self.results
    Label(label) =>
      match self.frame_for_label(label) {
        Some(frame) => frame_wasm_types(frame)
        None => []
      }
  }
  let vals = self.peek_typed_list(wasm_types)
  self.push_op(pos, BrIf(cond, target, self.append_current_state(vals)))
}

///|
/// `br_table`。`depths` は **default を先頭**にした Wasm ブロック深さ列
/// （Wasm AST は `BrTable(targets, default)` なので `[default] ++ targets`）。
/// 全ターゲットの Wasm 型列は一致していなければならない（状態部分は共通）。
pub fn Builder::br_table(
  self : Builder,
  depths : Array[Int32],
) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  let index = self.pop_typed(I32)
  if depths.length() == 0 {
    raise build_err(BadBranch, "br_table requires at least one target")
  }
  let n = self.frames.length()
  let targets : Array[BranchTarget] = []
  let mut common : Array[SType] = []
  let mut first = true
  for depth in depths {
    if depth < 0 || depth > n {
      raise build_err(
        BadBranch,
        "br_table depth \{depth} out of range (enclosing blocks = \{n})",
      )
    }
    let target = if depth == n {
      BranchTarget::Function
    } else {
      BranchTarget::Label(self.frames[n - 1 - depth].label)
    }
    self.mark_escaped(target)
    let wasm_types = self.target_wasm_types(target)
    if first {
      common = wasm_types
      first = false
    } else if !type_lists_equal(wasm_types, common) {
      raise build_err(TypeMismatch, "br_table target types must all be equal")
    }
    targets.push(target)
  }
  let vals = self.pop_typed_list(common)
  self.term = Some(BrTable(index, targets, self.append_current_state(vals)))
}

///|
/// Legacy EH の `try` 領域を開始する。
pub fn Builder::try_(
  self : Builder,
  params : Array[SType],
  results : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let pos = self.advance()
  self.start_region(TryRegion, pos, None, params, results)
}

///|
fn Builder::finalize_catch_region(
  self : Builder,
  frame : BuilderFrame,
) -> (Region, Bool) raise BuildError {
  let term = match self.term {
    Some(t) => t
    None =>
      if self.rest_unreachable {
        Unreachable
      } else {
        let wasm_results = slice_types(frame.results, frame.value_result_count)
        let vals = self.pop_typed_list(wasm_results)
        if self.stack.length() > 0 {
          raise build_err(
            TypeMismatch,
            "type mismatch: values remaining on stack at end of catch (expected \{wasm_results.length()} result(s), found \{wasm_results.length() + self.stack.length()})",
          )
        }
        Yield(self.append_current_state(vals))
      }
  }
  let escaped = self.escaped[self.escaped.length() - 1]
  let reachable = region_term_reaches_parent(frame.kind, escaped, term)
  let region : Region = {
    label: Some(frame.label),
    params: frame.try_catch_params,
    param_values: frame.try_catch_param_values,
    results: frame.results,
    value_param_count: frame.try_catch_payload.length(),
    value_result_count: frame.value_result_count,
    ops: self.ops,
    term,
  }
  (region, reachable)
}

///|
/// Legacy EH の `catch` / `catch_all` 節を開始する。
pub fn Builder::catch_(
  self : Builder,
  tag : Int32?,
  payload_types : Array[SType],
) -> Unit raise BuildError {
  let frame = self.checked_frame(TryRegion, "catch")
  if !frame.try_catch_started {
    let (try_region, try_reachable) = self.finalize_region(frame)
    frame.try_region = Some(try_region)
    frame.try_reachable = try_reachable
    frame.eh_active = false
    frame.eh_in_catch = true
    frame.try_catch_started = true
  } else {
    let (catch_region, catch_reachable) = self.finalize_catch_region(frame)
    frame.try_catches.push({
      tag: frame.try_catch_tag,
      payload_types: frame.try_catch_payload,
      region: catch_region,
    })
    frame.try_reachable = frame.try_reachable || catch_reachable
  }
  let (c_params, c_param_values) = self.make_region_params(payload_types)
  let (child_stack, child_state) = self.make_child_stack_state(
    c_param_values,
    payload_types.length(),
  )
  frame.try_catch_tag = tag
  frame.try_catch_payload = payload_types
  frame.try_catch_params = c_params
  frame.try_catch_param_values = c_param_values
  self.stack = child_stack
  self.ops = []
  self.term = None
  self.rest_unreachable = false
  self.state = child_state
}

///|
/// Legacy EH の `try` 領域を閉じ、`OpKind::LegacyTry` を親へ追加する。
/// `delegate_depth` が `Some(d)` のとき、外側 `d` 個の制御フレームのうち
/// 有効な EH ハンドラ数を `delegate_skip` として記録する。
pub fn Builder::end_try(
  self : Builder,
  delegate_depth : Int32?,
) -> Unit raise BuildError {
  let frame = self.checked_frame(TryRegion, "end_try")
  let delegate_skip : Int32? = match delegate_depth {
    None => None
    Some(depth) => {
      if frame.try_catch_started {
        raise build_err(BadRegion, "end_try: delegate after catch")
      }
      let outer_count = self.frames.length() - 1
      if depth < 0 || depth > outer_count {
        raise build_err(
          BadBranch,
          "invalid legacy delegate depth \{depth} (enclosing blocks = \{outer_count})",
        )
      }
      let mut skip = 0
      for j = 0; j < depth; j = j + 1 {
        if self.frames[outer_count - 1 - j].eh_active {
          skip += 1
        }
      }
      Some(skip)
    }
  }
  let (try_region, reachable) = if frame.try_catch_started {
    let (catch_region, catch_reachable) = self.finalize_catch_region(frame)
    frame.try_catches.push({
      tag: frame.try_catch_tag,
      payload_types: frame.try_catch_payload,
      region: catch_region,
    })
    let tr = match frame.try_region {
      Some(r) => r
      None => raise build_err(BadRegion, "end_try: missing try region")
    }
    (tr, frame.try_reachable || catch_reachable)
  } else {
    self.finalize_region(frame)
  }
  self.restore_parent(frame)
  let out = self.fresh_values(frame.results)
  self.ops.push({
    pos: frame.pos,
    kind: LegacyTry(
      frame.entry,
      try_region,
      frame.try_catches,
      delegate_skip,
      out,
    ),
  })
  self.apply_region_out(frame, out, reachable)
}

///|
/// Legacy EH の `throw <tag>`。ペイロード値をスタックから pop して終端する。
pub fn Builder::throw_op(
  self : Builder,
  tag : Int32,
  payload_types : Array[SType],
) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  let vals = self.pop_typed_list(payload_types)
  self.term = Some(Throw(tag, payload_types, vals))
}

///|
/// Legacy EH の `rethrow <depth>`。`depth` 番目の外側 `catch` 領域の例外を再送出する。
pub fn Builder::rethrow_op(
  self : Builder,
  depth : Int32,
) -> Unit raise BuildError {
  self.check_open()
  let _ = self.advance()
  let n = self.frames.length()
  if depth < 0 || depth >= n {
    raise build_err(
      BadBranch,
      "rethrow depth \{depth} out of range (enclosing blocks = \{n})",
    )
  }
  let target = self.frames[n - 1 - depth]
  if target.kind != TryRegion || !target.eh_in_catch {
    raise build_err(
      BadBranch,
      "rethrow depth \{depth} does not target an active catch block",
    )
  }
  self.term = Some(Rethrow(target.label))
}
