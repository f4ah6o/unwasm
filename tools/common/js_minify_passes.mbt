///|
/// Pass 2D: Eliminates dead unit-block locals inside top-level function bodies.
/// Any non-parameter local `x` whose ONLY occurrences in the function body are
/// `let x;` and `x=undefined;` is never read and has no side effects, so both
/// its declaration and assignments are stripped.
fn elim_dead_undef_locals(src : String) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
  let mut depth = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      i = end
      continue
    }
    if depth == 0 &&
      prev_non_ws != 46 &&
      starts_with_at(src, i, "function") &&
      (i + 8 >= n || !is_js_ident_part(src.code_unit_at(i + 8).to_int())) {
      let fn_start = i
      let mut p = i + 8
      let mut param_start = -1
      let mut param_end = -1
      let mut body_start = -1
      let mut fn_depth = 0
      while p < n {
        let ch = src.code_unit_at(p).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          p = skip_js_string(src, p)
          continue
        }
        if body_start == -1 {
          if ch == 40 && param_start == -1 {
            param_start = p + 1
          } else if ch == 41 && param_end == -1 && param_start != -1 {
            param_end = p
          } else if ch == 123 {
            body_start = p
            fn_depth = 1
          }
        } else if ch == 123 {
          fn_depth += 1
        } else if ch == 125 {
          fn_depth -= 1
          if fn_depth == 0 {
            p += 1
            break
          }
        }
        p += 1
      }
      let fn_end = p
      if body_start == -1 {
        out.write_string(slice_str(src, fn_start, fn_end))
        i = fn_end
        prev_non_ws = 125
        continue
      }
      let params : Map[String, Bool] = Map([])
      if param_start != -1 && param_end > param_start {
        let mut q = param_start
        while q < param_end {
          let ch = src.code_unit_at(q).to_int()
          if is_js_ident_start(ch) {
            let s0 = q
            q += 1
            while q < param_end &&
                  is_js_ident_part(src.code_unit_at(q).to_int()) {
              q += 1
            }
            params[slice_str(src, s0, q)] = true
            continue
          }
          q += 1
        }
      }
      let decl_empty : Map[String, Bool] = Map([])
      let other_use : Map[String, Bool] = Map([])
      let mut k = body_start + 1
      let mut pnw = 123
      while k < fn_end - 1 {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          k = skip_js_string(src, k)
          pnw = ch
          continue
        }
        let at_stmt = pnw == 59 || pnw == 123 || pnw == 125 || pnw == 10
        if at_stmt && starts_with_at(src, k, "let ") {
          let id_s = k + 4
          if id_s < fn_end - 1 &&
            is_js_ident_start(src.code_unit_at(id_s).to_int()) {
            let mut id_e = id_s + 1
            while id_e < fn_end - 1 &&
                  is_js_ident_part(src.code_unit_at(id_e).to_int()) {
              id_e += 1
            }
            if id_e < fn_end - 1 && src.code_unit_at(id_e).to_int() == 59 {
              let id = slice_str(src, id_s, id_e)
              if decl_empty.contains(id) {
                other_use[id] = true
              } else {
                decl_empty[id] = true
              }
              k = id_e + 1
              pnw = 59
              continue
            }
          }
        }
        if is_js_ident_start(ch) {
          let s0 = k
          k += 1
          while k < fn_end - 1 && is_js_ident_part(src.code_unit_at(k).to_int()) {
            k += 1
          }
          if pnw != 46 {
            let id = slice_str(src, s0, k)
            if at_stmt && starts_with_at(src, k, "=undefined;") {
              k += 11
              pnw = 59
              continue
            }
            if !is_js_reserved_word(id) && id != "undefined" {
              other_use[id] = true
            }
          }
          pnw = src.code_unit_at(k - 1).to_int()
          continue
        }
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        } else if ch == 10 {
          pnw = 10
        }
        k += 1
      }
      let dead_set : Map[String, Bool] = Map([])
      decl_empty.each(fn(id, _) {
        if !params.contains(id) && !other_use.contains(id) {
          dead_set[id] = true
        }
      })
      if dead_set.length() == 0 {
        out.write_string(slice_str(src, fn_start, fn_end))
        i = fn_end
        prev_non_ws = 125
        continue
      }
      out.write_string(slice_str(src, fn_start, body_start + 1))
      k = body_start + 1
      pnw = 123
      while k < fn_end {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          let end = skip_js_string(src, k)
          out.write_string(slice_str(src, k, end))
          pnw = ch
          k = end
          continue
        }
        let at_stmt = pnw == 59 || pnw == 123 || pnw == 125 || pnw == 10
        if at_stmt && starts_with_at(src, k, "let ") {
          let id_s = k + 4
          if id_s < fn_end - 1 &&
            is_js_ident_start(src.code_unit_at(id_s).to_int()) {
            let mut id_e = id_s + 1
            while id_e < fn_end - 1 &&
                  is_js_ident_part(src.code_unit_at(id_e).to_int()) {
              id_e += 1
            }
            if id_e < fn_end - 1 && src.code_unit_at(id_e).to_int() == 59 {
              let id = slice_str(src, id_s, id_e)
              if dead_set.contains(id) {
                k = id_e + 1
                continue
              }
            }
          }
        }
        if at_stmt && is_js_ident_start(ch) {
          let s0 = k
          let mut id_e = k + 1
          while id_e < fn_end - 1 &&
                is_js_ident_part(src.code_unit_at(id_e).to_int()) {
            id_e += 1
          }
          if starts_with_at(src, id_e, "=undefined;") {
            let id = slice_str(src, s0, id_e)
            if dead_set.contains(id) {
              k = id_e + 11
              continue
            }
          }
        }
        out.write_char(Int32::unsafe_to_char(ch))
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        } else if ch == 10 {
          pnw = 10
        }
        k += 1
      }
      i = fn_end
      prev_non_ws = 125
      continue
    }
    if c == 123 {
      depth += 1
    } else if c == 125 && depth > 0 {
      depth -= 1
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }
  out.to_string()
}

///|
/// Pass 2F: Collapses redundant MoonBit array bounds-check sequences on statically
/// sized `rt.fn_sig_<S>` dispatch tables inside top-level functions:
///   `const a=rt.fn_sig_7;const b=42>>>0<a.length?a[42]:$e();` + immediate call
///   -> `rt.fn_sig_7[42](...)`
/// Strictly verified via exact per-function occurrence counts on `a` (3) and `b` (2).
fn collapse_fn_sig_calls(src : String) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
  let mut depth = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      i = end
      continue
    }
    if depth == 0 &&
      prev_non_ws != 46 &&
      starts_with_at(src, i, "function") &&
      (i + 8 >= n || !is_js_ident_part(src.code_unit_at(i + 8).to_int())) {
      let fn_start = i
      let mut p = i + 8
      let mut fn_depth = 0
      let mut entered = false
      while p < n {
        let ch = src.code_unit_at(p).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          p = skip_js_string(src, p)
          continue
        }
        if ch == 123 {
          fn_depth += 1
          entered = true
        } else if ch == 125 {
          fn_depth -= 1
          if entered && fn_depth == 0 {
            p += 1
            break
          }
        }
        p += 1
      }
      let fn_end = p
      // Quick bailout if function doesn't reference `rt.fn_sig_`
      let mut has_fn_sig = false
      let mut s_scan = fn_start
      while s_scan + 10 <= fn_end {
        if starts_with_at(src, s_scan, "rt.fn_sig_") {
          has_fn_sig = true
          break
        }
        s_scan += 1
      }
      if !has_fn_sig {
        out.write_string(slice_str(src, fn_start, fn_end))
        i = fn_end
        prev_non_ws = 125
        continue
      }
      // Count identifier occurrences inside this function
      let counts : Map[String, Int32] = Map([])
      let mut k = fn_start
      let mut pnw = 0
      while k < fn_end {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          k = skip_js_string(src, k)
          pnw = ch
          continue
        }
        if is_js_ident_start(ch) {
          let s0 = k
          k += 1
          while k < fn_end && is_js_ident_part(src.code_unit_at(k).to_int()) {
            k += 1
          }
          if pnw != 46 {
            let id = slice_str(src, s0, k)
            match counts.get(id) {
              Some(cnt) => counts[id] = cnt + 1
              None => counts[id] = 1
            }
          }
          pnw = src.code_unit_at(k - 1).to_int()
          continue
        }
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        }
        k += 1
      }
      // Rewrite `const <arr>=rt.fn_sig_<S>;const <f>=<slot>>>>0<<arr>.length?<arr>[<slot>]:$<oob>();`
      k = fn_start
      pnw = 0
      while k < fn_end {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          let end = skip_js_string(src, k)
          out.write_string(slice_str(src, k, end))
          pnw = ch
          k = end
          continue
        }
        if (pnw == 0 || pnw == 59 || pnw == 123 || pnw == 125 || pnw == 10) &&
          starts_with_at(src, k, "const ") {
          let mut q = k + 6
          if q < fn_end && is_js_ident_start(src.code_unit_at(q).to_int()) {
            let arr_s = q
            q += 1
            while q < fn_end && is_js_ident_part(src.code_unit_at(q).to_int()) {
              q += 1
            }
            let arr = slice_str(src, arr_s, q)
            if starts_with_at(src, q, "=rt.fn_sig_") {
              q += 11
              let sig_s = q
              while q < fn_end &&
                    is_ascii_digit_code(src.code_unit_at(q).to_int()) {
                q += 1
              }
              let sig_e = q
              if sig_e > sig_s && starts_with_at(src, q, ";if(") {
                let sig = slice_str(src, sig_s, sig_e)
                let mut q2 = q + 4
                let slot_s = q2
                while q2 < fn_end &&
                      is_ascii_digit_code(src.code_unit_at(q2).to_int()) {
                  q2 += 1
                }
                let slot_e = q2
                if slot_e > slot_s {
                  let slot = slice_str(src, slot_s, slot_e)
                  let pat = ">>>0<\{arr}.length){\{arr}[\{slot}]="
                  if starts_with_at(src, q2, pat) {
                    let val_s = q2 + pat.length()
                    let mut q3 = val_s
                    while q3 < fn_end &&
                          is_js_ident_part(src.code_unit_at(q3).to_int()) {
                      q3 += 1
                    }
                    let val_e = q3
                    if val_e > val_s && starts_with_at(src, q3, ";}else{") {
                      let mut q4 = q3 + 7
                      if q4 < fn_end &&
                        is_js_ident_start(src.code_unit_at(q4).to_int()) {
                        q4 += 1
                        while q4 < fn_end &&
                              is_js_ident_part(src.code_unit_at(q4).to_int()) {
                          q4 += 1
                        }
                        if starts_with_at(src, q4, "();}") {
                          let after_end = q4 + 4
                          let arr_dead = counts.get(arr).unwrap_or(0) == 3 ||
                            is_ident_dead_in_block(src, after_end, fn_end, arr)
                          if arr_dead {
                            let val = slice_str(src, val_s, val_e)
                            out.write_string(
                              "rt.fn_sig_\{sig}[\{slot}]=\{val};",
                            )
                            k = after_end
                            pnw = 59
                            continue
                          }
                        }
                      }
                    }
                  }
                }
              } else if sig_e > sig_s && starts_with_at(src, q, ";const ") {
                let sig = slice_str(src, sig_s, sig_e)
                q += 7
                if q < fn_end && is_js_ident_start(src.code_unit_at(q).to_int()) {
                  let f_s = q
                  q += 1
                  while q < fn_end &&
                        is_js_ident_part(src.code_unit_at(q).to_int()) {
                    q += 1
                  }
                  let f = slice_str(src, f_s, q)
                  if f != arr &&
                    q < fn_end &&
                    src.code_unit_at(q).to_int() == 61 {
                    q += 1
                    let slot_s = q
                    let mut pdepth = 0
                    while q < fn_end {
                      let sc = src.code_unit_at(q).to_int()
                      if sc == 40 {
                        pdepth += 1
                      } else if sc == 41 {
                        pdepth -= 1
                      } else if sc == 59 {
                        break
                      } else if pdepth == 0 && starts_with_at(src, q, ">>>0<") {
                        break
                      }
                      q += 1
                    }
                    let slot_e = q
                    if slot_e > slot_s && starts_with_at(src, q, ">>>0<") {
                      let slot = slice_str(src, slot_s, slot_e)
                      let check_pat = ">>>0<\{arr}.length?\{arr}[\{slot}]:"
                      if starts_with_at(src, q, check_pat) {
                        let mut q2 = q + check_pat.length()
                        if q2 < fn_end &&
                          is_js_ident_start(src.code_unit_at(q2).to_int()) {
                          q2 += 1
                          while q2 < fn_end &&
                                is_js_ident_part(src.code_unit_at(q2).to_int()) {
                            q2 += 1
                          }
                          if starts_with_at(src, q2, "();") {
                            q2 += 3
                            let arr_dead = counts.get(arr).unwrap_or(0) == 3 ||
                              is_ident_dead_in_block(src, q2, fn_end, arr)
                            if arr_dead {
                              let call_direct = "\{f}("
                              let call_ret = "return \{f}("
                              if starts_with_at(src, q2, call_direct) {
                                let after_call = q2 + call_direct.length()
                                let f_dead = counts.get(f).unwrap_or(0) == 2 ||
                                  is_ident_dead_in_block(
                                    src, after_call, fn_end, f,
                                  )
                                if f_dead {
                                  out.write_string("rt.fn_sig_\{sig}[\{slot}](")
                                  k = after_call
                                  pnw = 40
                                  continue
                                }
                              } else if starts_with_at(src, q2, call_ret) {
                                let after_call = q2 + call_ret.length()
                                let f_dead = counts.get(f).unwrap_or(0) == 2 ||
                                  is_ident_dead_in_block(
                                    src, after_call, fn_end, f,
                                  )
                                if f_dead {
                                  out.write_string(
                                    "return rt.fn_sig_\{sig}[\{slot}](",
                                  )
                                  k = after_call
                                  pnw = 40
                                  continue
                                }
                              } else if starts_with_at(src, q2, "const ") {
                                let mut q3 = q2 + 6
                                if q3 < fn_end &&
                                  is_js_ident_start(
                                    src.code_unit_at(q3).to_int(),
                                  ) {
                                  let r_s = q3
                                  q3 += 1
                                  while q3 < fn_end &&
                                        is_js_ident_part(
                                          src.code_unit_at(q3).to_int(),
                                        ) {
                                    q3 += 1
                                  }
                                  let r_name = slice_str(src, r_s, q3)
                                  let eq_call = "=\{f}("
                                  if starts_with_at(src, q3, eq_call) {
                                    let after_call = q3 + eq_call.length()
                                    let f_dead = counts.get(f).unwrap_or(0) == 2 ||
                                      is_ident_dead_in_block(
                                        src, after_call, fn_end, f,
                                      )
                                    if f_dead {
                                      out.write_string(
                                        "const \{r_name}=rt.fn_sig_\{sig}[\{slot}](",
                                      )
                                      k = after_call
                                      pnw = 40
                                      continue
                                    }
                                  }
                                }
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        out.write_char(Int32::unsafe_to_char(ch))
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        } else if ch == 10 {
          pnw = 10
        }
        k += 1
      }
      i = fn_end
      prev_non_ws = 125
      continue
    }
    if c == 123 {
      depth += 1
    } else if c == 125 && depth > 0 {
      depth -= 1
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }
  out.to_string()
}

///|
/// Pass 2E: Inside top-level functions whose first parameter is `rt`, hoists
/// `let <m>=rt.mem;` when `rt.mem` is read >= 3 times and neither `rt` nor
/// `rt.mem` is reassigned in the function body.
fn hoist_rt_mem(src : String) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
  let mut depth = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      i = end
      continue
    }
    if depth == 0 &&
      prev_non_ws != 46 &&
      starts_with_at(src, i, "function") &&
      (i + 8 >= n || !is_js_ident_part(src.code_unit_at(i + 8).to_int())) {
      let fn_start = i
      let mut p = i + 8
      let mut param_start = -1
      let mut param_end = -1
      let mut body_start = -1
      let mut fn_depth = 0
      while p < n {
        let ch = src.code_unit_at(p).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          p = skip_js_string(src, p)
          continue
        }
        if body_start == -1 {
          if ch == 40 && param_start == -1 {
            param_start = p + 1
          } else if ch == 41 && param_end == -1 && param_start != -1 {
            param_end = p
          } else if ch == 123 {
            body_start = p
            fn_depth = 1
          }
        } else if ch == 123 {
          fn_depth += 1
        } else if ch == 125 {
          fn_depth -= 1
          if fn_depth == 0 {
            p += 1
            break
          }
        }
        p += 1
      }
      let fn_end = p
      let has_rt_param = body_start != -1 &&
        param_start != -1 &&
        param_end >= param_start + 2 &&
        starts_with_at(src, param_start, "rt") &&
        (
          param_start + 2 == param_end ||
          src.code_unit_at(param_start + 2).to_int() == 44
        )
      if !has_rt_param {
        out.write_string(slice_str(src, fn_start, fn_end))
        i = fn_end
        prev_non_ws = 125
        continue
      }
      let used : Map[String, Bool] = Map([])
      let mut q = param_start
      while q < param_end {
        let ch = src.code_unit_at(q).to_int()
        if is_js_ident_start(ch) {
          let s0 = q
          q += 1
          while q < param_end && is_js_ident_part(src.code_unit_at(q).to_int()) {
            q += 1
          }
          used[slice_str(src, s0, q)] = true
          continue
        }
        q += 1
      }
      let mut rt_mem_cnt = 0
      let mut can_hoist = true
      let mut k = body_start + 1
      let mut pnw = 123
      while k < fn_end - 1 {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          k = skip_js_string(src, k)
          pnw = ch
          continue
        }
        if is_js_ident_start(ch) {
          let s0 = k
          k += 1
          while k < fn_end - 1 && is_js_ident_part(src.code_unit_at(k).to_int()) {
            k += 1
          }
          if pnw != 46 {
            let id = slice_str(src, s0, k)
            used[id] = true
            if id == "rt" {
              if starts_with_at(src, k, ".mem") &&
                (
                  k + 4 >= fn_end - 1 ||
                  !is_js_ident_part(src.code_unit_at(k + 4).to_int())
                ) {
                if is_assign_op_at(src, k + 4) {
                  can_hoist = false
                } else {
                  rt_mem_cnt += 1
                }
                k += 4
                pnw = 109
                continue
              } else if is_assign_op_at(src, k) {
                can_hoist = false
              }
            }
          }
          pnw = src.code_unit_at(k - 1).to_int()
          continue
        }
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        }
        k += 1
      }
      if !can_hoist || rt_mem_cnt < 3 {
        out.write_string(slice_str(src, fn_start, fn_end))
        i = fn_end
        prev_non_ws = 125
        continue
      }
      let mut next_idx = 0
      let mut mem_alias = encode_local_name(next_idx)
      next_idx += 1
      while is_js_reserved_word(mem_alias) || used.contains(mem_alias) {
        mem_alias = encode_local_name(next_idx)
        next_idx += 1
      }
      out.write_string(slice_str(src, fn_start, body_start + 1))
      out.write_string("let \{mem_alias}=rt.mem;")
      k = body_start + 1
      pnw = 123
      while k < fn_end {
        let ch = src.code_unit_at(k).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          let end = skip_js_string(src, k)
          out.write_string(slice_str(src, k, end))
          pnw = ch
          k = end
          continue
        }
        if pnw != 46 &&
          starts_with_at(src, k, "rt.mem") &&
          (
            k + 6 >= fn_end ||
            !is_js_ident_part(src.code_unit_at(k + 6).to_int())
          ) {
          out.write_string(mem_alias)
          pnw = mem_alias.code_unit_at(mem_alias.length() - 1).to_int()
          k += 6
          continue
        }
        if is_js_ident_start(ch) {
          let s0 = k
          k += 1
          while k < fn_end && is_js_ident_part(src.code_unit_at(k).to_int()) {
            k += 1
          }
          out.write_string(slice_str(src, s0, k))
          pnw = src.code_unit_at(k - 1).to_int()
          continue
        }
        out.write_char(Int32::unsafe_to_char(ch))
        if !is_ascii_space_code(ch) && ch != 10 {
          pnw = ch
        }
        k += 1
      }
      i = fn_end
      prev_non_ws = 125
      continue
    }
    if c == 123 {
      depth += 1
    } else if c == 125 && depth > 0 {
      depth -= 1
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }
  strip_single_jump_braces(out.to_string())
}

///|
/// Pass 2G: Strips redundant braces around single-statement `continue`, `break`,
/// and bare `return;` inside `if(...)` blocks:
///   `if(c){continue;}\n` -> `if(c)continue;`
///   `if(c){break L;}\n`  -> `if(c)break L;`
///   `if(c){return;}\n`   -> `if(c)return;`
/// Safe even before `else` because none of these statements can contain an `if`.
fn strip_single_jump_braces(src : String) -> String {
  let n = src.length()
  let out = StringBuilder(capacity=n)
  let mut i = 0
  let mut prev_non_ws = 0
  while i < n {
    let c = src.code_unit_at(i).to_int()
    if c == 34 || c == 39 || c == 96 {
      let end = skip_js_string(src, i)
      out.write_string(slice_str(src, i, end))
      prev_non_ws = c
      i = end
      continue
    }
    if prev_non_ws != 46 &&
      !is_js_ident_part(prev_non_ws) &&
      starts_with_at(src, i, "if(") {
      let mut p = i + 3
      let mut pdepth = 1
      while p < n && pdepth > 0 {
        let ch = src.code_unit_at(p).to_int()
        if ch == 34 || ch == 39 || ch == 96 {
          p = skip_js_string(src, p)
          continue
        }
        if ch == 40 {
          pdepth += 1
        } else if ch == 41 {
          pdepth -= 1
        }
        p += 1
      }
      if pdepth == 0 && p < n && src.code_unit_at(p).to_int() == 123 {
        let stmt_s = p + 1
        let mut q = -1
        if starts_with_at(src, stmt_s, "continue;") {
          q = stmt_s + 9
        } else if starts_with_at(src, stmt_s, "break;") {
          q = stmt_s + 6
        } else if starts_with_at(src, stmt_s, "return;") {
          q = stmt_s + 7
        } else if starts_with_at(src, stmt_s, "continue ") {
          let mut r = stmt_s + 9
          if r < n && is_js_ident_start(src.code_unit_at(r).to_int()) {
            r += 1
            while r < n && is_js_ident_part(src.code_unit_at(r).to_int()) {
              r += 1
            }
            if r < n && src.code_unit_at(r).to_int() == 59 {
              q = r + 1
            }
          }
        } else if starts_with_at(src, stmt_s, "break ") {
          let mut r = stmt_s + 6
          if r < n && is_js_ident_start(src.code_unit_at(r).to_int()) {
            r += 1
            while r < n && is_js_ident_part(src.code_unit_at(r).to_int()) {
              r += 1
            }
            if r < n && src.code_unit_at(r).to_int() == 59 {
              q = r + 1
            }
          }
        }
        if q != -1 && q < n && src.code_unit_at(q).to_int() == 125 {
          out.write_string(slice_str(src, i, p))
          out.write_string(slice_str(src, stmt_s, q))
          let mut next_i = q + 1
          if next_i < n && src.code_unit_at(next_i).to_int() == 10 {
            next_i += 1
          }
          prev_non_ws = 59
          i = next_i
          continue
        }
      }
    }
    out.write_char(Int32::unsafe_to_char(c))
    if !is_ascii_space_code(c) && c != 10 {
      prev_non_ws = c
    }
    i += 1
  }
  out.to_string()
}
