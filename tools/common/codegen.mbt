///|
#derive(Eq, Debug)
pub(all) struct ChunkFunc {
  name : String
  params : String
  ret_type : String
  raises : Bool
}

///|
#derive(Eq, Debug)
pub(all) struct EmbedBlob {
  key : String
  getter_sym : String
  blob_sym : String
  abs_path : String
}

///|
pub fn embed_spec_for(key : String) -> (String, String)? {
  match key {
    "data" => Some(("w2m_embed_data_ptr", "w2m_blob_data"))
    "initrd" => Some(("w2m_embed_initrd_ptr", "w2m_blob_initrd"))
    "disk" => Some(("w2m_embed_disk_ptr", "w2m_blob_disk"))
    "data_img" => Some(("w2m_embed_data_img_ptr", "w2m_blob_data_img"))
    _ => None
  }
}

///|
fn is_digit(c : Char) -> Bool {
  c >= '0' && c <= '9'
}

///|
/// Parse `name = "..."` from a `moon.mod` file.
pub fn parse_mod_name(moon_mod : String) -> String? {
  let lines = split_lines(moon_mod)
  for line in lines {
    let t = trim_ascii(line)
    if t.has_prefix("name") {
      let chars = t.to_array()
      let n = chars.length()
      let mut i = 4
      while i < n && (chars[i] == ' ' || chars[i] == '\t') {
        i += 1
      }
      if i < n && chars[i] == '=' {
        i += 1
        while i < n && (chars[i] == ' ' || chars[i] == '\t') {
          i += 1
        }
        if i < n && chars[i] == '"' {
          i += 1
          let start = i
          while i < n && chars[i] != '"' {
            i += 1
          }
          if i < n && chars[i] == '"' {
            return Some(slice_chars(chars, start, i))
          }
        }
      }
    }
  }
  None
}

///|
/// Extract generated function headers, including multi-value returns and typed raises.
pub fn parse_chunk_funcs(funcs_mbt : String) -> Array[ChunkFunc] {
  let out : Array[ChunkFunc] = []
  let lines = split_lines(funcs_mbt)
  for line in lines {
    if !line.has_prefix("pub fn f_") {
      continue
    }
    let chars = line.to_array()
    let n = chars.length()
    // "pub fn " is 7 chars, "f_" starts at 7
    let name_start = 7
    let mut i = 9
    while i < n && is_digit(chars[i]) {
      i += 1
    }
    if i == 9 {
      continue
    }
    if i + 3 <= n &&
      chars[i] == '_' &&
      chars[i + 1] == 'e' &&
      chars[i + 2] == 'h' {
      i += 3
    }
    if i >= n || chars[i] != '(' {
      continue
    }
    let name = slice_chars(chars, name_start, i)
    let params_start = i + 1
    i += 1
    let mut depth = 0
    while i < n {
      if chars[i] == ')' {
        if depth == 0 {
          break
        }
        depth -= 1
      } else if chars[i] == '(' {
        depth += 1
      }
      i += 1
    }
    if i >= n {
      continue
    }
    let params = slice_chars(chars, params_start, i)
    i += 1
    // Expect " -> "
    if i + 4 > n ||
      chars[i] != ' ' ||
      chars[i + 1] != '-' ||
      chars[i + 2] != '>' ||
      chars[i + 3] != ' ' {
      continue
    }
    i += 4
    let ret_start = i
    let mut raise_at = -1
    while i < n && chars[i] != '{' {
      if i + 7 <= n && slice_chars(chars, i, i + 7) == " raise " {
        raise_at = i
      }
      i += 1
    }
    if i >= n {
      continue
    }
    let ret_end = if raise_at >= 0 { raise_at } else { i }
    let ret_type = trim_ascii(slice_chars(chars, ret_start, ret_end))
    if ret_type.length() > 0 {
      out.push({ name, params, ret_type, raises: raise_at >= 0, })
    }
  }
  out
}

///|
/// Extract parameter names (`rt`, `p_0`, ...) from `"rt : @rt.Runtime, p_0 : Int"`.
pub fn extract_param_names(params : String) -> Array[String] {
  let out : Array[String] = []
  let chars = params.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n {
    let start = i
    let mut depth = 0
    while i < n {
      let ch = chars[i]
      if ch == ',' && depth == 0 {
        break
      }
      if ch == '(' {
        depth += 1
      }
      if ch == ')' {
        depth -= 1
      }
      i += 1
    }
    let seg = trim_ascii(slice_chars(chars, start, i))
    if seg.length() > 0 {
      let sc = seg.to_array()
      let mut colon = sc.length()
      for k = 0; k < sc.length(); k = k + 1 {
        if sc[k] == ':' {
          colon = k
          break
        }
      }
      let pname = trim_ascii(slice_chars(sc, 0, colon))
      if pname.length() > 0 {
        out.push(pname)
      }
    }
    i += 1
  }
  out
}

///|
pub fn join_strings(items : Array[String], sep : String) -> String {
  let sb = StringBuilder()
  for i = 0; i < items.length(); i = i + 1 {
    if i > 0 {
      sb.write_string(sep)
    }
    sb.write_string(items[i])
  }
  sb.to_string()
}

///|
pub fn gen_boot_split_pkg(mod_name : String) -> String {
  "import {\n  \"\{mod_name}/rt\" @rt,\n}\n\nwarnings = \"-1-2-10-14-15-37\"\n"
}

///|
/// Return true if a chunk `funcs.mbt` exports `pub fn register_chunk(rt : @rt.Runtime)`.
pub fn has_register_chunk(funcs_mbt : String) -> Bool {
  funcs_mbt.contains("pub fn register_chunk(rt : @rt.Runtime)")
}

///|
/// Generate lightweight per-chunk extern declarations (`w2m_register_chunk_NNN`)
/// instead of per-function trampolines.
pub fn gen_boot_split_chunk_externs(chunks : Array[String]) -> String {
  let sorted = chunks.copy()
  sorted.sort_by(fn(a, b) { a.compare(b) })
  let lines : Array[String] = Array(capacity=sorted.length())
  for c in sorted {
    lines.push(
      "///|\n#owned(rt)\nextern \"C\" fn w2m_register_\{c}(rt : @rt.Runtime) -> Unit = \"w2m_register_\{c}\"\n",
    )
  }
  join_strings(lines, "\n")
}

///|
/// Rewrite `@chunk_NNN.register_chunk(rt)` calls in `boot/register.mbt` to
/// `w2m_register_chunk_NNN(rt)`.
pub fn rewrite_register_mbt_chunks(orig_reg : String) -> String {
  let chars = orig_reg.to_array()
  let n = chars.length()
  let sb = StringBuilder(capacity=n + 64)
  let suffix = ".register_chunk(rt)".to_array()
  let slen = suffix.length()
  let mut i = 0
  while i < n {
    if chars[i] == '@' &&
      i + 7 < n &&
      chars[i + 1] == 'c' &&
      chars[i + 2] == 'h' &&
      chars[i + 3] == 'u' &&
      chars[i + 4] == 'n' &&
      chars[i + 5] == 'k' &&
      chars[i + 6] == '_' {
      let c_start = i + 1
      let mut j = i + 7
      while j < n && is_digit(chars[j]) {
        j += 1
      }
      if j > i + 7 && j + slen <= n {
        let mut ok = true
        for k = 0; k < slen; k = k + 1 {
          if chars[j + k] != suffix[k] {
            ok = false
            break
          }
        }
        if ok {
          let cname = slice_chars(chars, c_start, j)
          sb.write_string("w2m_register_\{cname}(rt)")
          i = j + slen
          continue
        }
      }
    }
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
pub fn gen_boot_split_externs(funcs : Array[ChunkFunc]) -> String {
  let sorted = funcs.copy()
  sorted.sort_by(fn(a, b) { a.name.compare(b.name) })
  let lines : Array[String] = Array(capacity=sorted.length())
  for f in sorted {
    lines.push(
      "///|\n#owned(rt)\nextern \"C\" fn w2m_\{f.name}(\{f.params}) -> \{f.ret_type} = \"w2m_\{f.name}\"\n",
    )
  }
  join_strings(lines, "\n")
}

///|
/// Rewrite `@chunk_NNN.f_MMM` references in `boot/register.mbt` to
/// `fn(rt, p_0, ...) { w2m_f_MMM(rt, p_0, ...) }`.
pub fn rewrite_register_mbt(
  orig_reg : String,
  func_map : Map[String, ChunkFunc],
) -> String {
  let chars = orig_reg.to_array()
  let n = chars.length()
  let sb = StringBuilder(capacity=n + 256)
  let mut i = 0
  while i < n {
    if chars[i] == '@' &&
      i + 7 < n &&
      chars[i + 1] == 'c' &&
      chars[i + 2] == 'h' &&
      chars[i + 3] == 'u' &&
      chars[i + 4] == 'n' &&
      chars[i + 5] == 'k' &&
      chars[i + 6] == '_' {
      let mut j = i + 7
      while j < n && is_digit(chars[j]) {
        j += 1
      }
      if j > i + 7 &&
        j + 3 < n &&
        chars[j] == '.' &&
        chars[j + 1] == 'f' &&
        chars[j + 2] == '_' {
        let fn_start = j + 1
        let mut k = j + 3
        while k < n && is_digit(chars[k]) {
          k += 1
        }
        if k > j + 3 {
          if k + 3 <= n &&
            chars[k] == '_' &&
            chars[k + 1] == 'e' &&
            chars[k + 2] == 'h' {
            k += 3
          }
          let fn_name = slice_chars(chars, fn_start, k)
          match func_map.get(fn_name) {
            Some(cf) => {
              let pnames = extract_param_names(cf.params)
              let p_csv = join_strings(pnames, ", ")
              sb.write_string("fn(\{p_csv}) { w2m_\{fn_name}(\{p_csv}) }")
              i = k
              continue
            }
            None => ()
          }
        }
      }
    }
    sb.write_char(chars[i])
    i += 1
  }
  sb.to_string()
}

///|
pub fn gen_cmd_boot_pkg(mod_name : String) -> String {
  "import {\n  \"\{mod_name}/boot_split\" @boot,\n  \"\{mod_name}/rt\" @rt,\n}\n\n" +
  "pkgtype(kind: \"executable\")\nsupported_targets = \"native\"\n" +
  "options(\n  \"native-stub\": [\"ffi.c\"],\n)\n"
}

///|
pub fn gen_panic_stub_c() -> String {
  "#include <stdio.h>\n#include <stdlib.h>\n" +
  "void moonbit_panic(void) {\n" +
  "  fprintf(stderr, \"\\n[moon-linux] moonbit_panic()\\n\");\n" +
  "  fflush(stderr);\n  abort();\n}\n"
}

///|
pub fn gen_embedded_blobs_asm(blobs : Array[EmbedBlob]) -> String {
  let lines : Array[String] = [
    "#ifdef __APPLE__", "#define SYM(name) _##name", ".section __DATA,__const", "#else",
    "#define SYM(name) name", ".section .rodata", "#endif", "",
  ]
  for b in blobs {
    let esc = escape_asm_string(b.abs_path)
    lines.push(".balign 8")
    lines.push(".globl SYM(\{b.blob_sym}_start)")
    lines.push(".globl SYM(\{b.blob_sym}_end)")
    lines.push("SYM(\{b.blob_sym}_start):")
    lines.push("    .incbin \"\{esc}\"")
    lines.push("SYM(\{b.blob_sym}_end):")
    lines.push("")
  }
  lines.push("#ifndef __APPLE__")
  lines.push(".section .note.GNU-stack,\"\",@progbits")
  lines.push("#endif")
  lines.push("")
  join_strings(lines, "\n")
}

///|
pub fn gen_embedded_blobs_c(blobs : Array[EmbedBlob]) -> String {
  let lines : Array[String] = ["#include <stddef.h>", "#include <stdint.h>", ""]
  for b in blobs {
    lines.push("extern const uint8_t \{b.blob_sym}_start[];")
    lines.push("extern const uint8_t \{b.blob_sym}_end[];")
    lines.push("const uint8_t *\{b.getter_sym}(size_t *out_len) {")
    lines.push(
      "  if (out_len) *out_len = (size_t)(\{b.blob_sym}_end - \{b.blob_sym}_start);",
    )
    lines.push("  return \{b.blob_sym}_start;")
    lines.push("}")
    lines.push("")
  }
  join_strings(lines, "\n")
}

///|
/// Translate `boot/register.mbt` assignments into a pure ESM `registerAll(rt)`.
pub fn gen_register_js(
  orig_reg_mbt : String,
  chunks : Array[String],
) -> (String, Int32) {
  let assigns : Array[(String, String, String, String)] = []
  let chars = orig_reg_mbt.to_array()
  let n = chars.length()
  let mut i = 0
  while i < n {
    // Match: rt.(fn_sig_\d+)\[(\d+)\]\s*=\s*@(chunk_\d+)\.(f_\d+)
    if i + 10 < n &&
      chars[i] == 'r' &&
      chars[i + 1] == 't' &&
      chars[i + 2] == '.' &&
      chars[i + 3] == 'f' &&
      chars[i + 4] == 'n' &&
      chars[i + 5] == '_' &&
      chars[i + 6] == 's' &&
      chars[i + 7] == 'i' &&
      chars[i + 8] == 'g' &&
      chars[i + 9] == '_' {
      let sig_start = i + 3
      let mut j = i + 10
      while j < n && is_digit(chars[j]) {
        j += 1
      }
      if j > i + 10 && j < n && chars[j] == '[' {
        let sig = slice_chars(chars, sig_start, j)
        let slot_start = j + 1
        j += 1
        while j < n && is_digit(chars[j]) {
          j += 1
        }
        if j > slot_start && j < n && chars[j] == ']' {
          let slot = slice_chars(chars, slot_start, j)
          j += 1
          while j < n && (chars[j] == ' ' || chars[j] == '\t') {
            j += 1
          }
          if j < n && chars[j] == '=' {
            j += 1
            while j < n && (chars[j] == ' ' || chars[j] == '\t') {
              j += 1
            }
            if j + 7 < n &&
              chars[j] == '@' &&
              chars[j + 1] == 'c' &&
              chars[j + 2] == 'h' &&
              chars[j + 3] == 'u' &&
              chars[j + 4] == 'n' &&
              chars[j + 5] == 'k' &&
              chars[j + 6] == '_' {
              let c_start = j + 1
              let mut k = j + 7
              while k < n && is_digit(chars[k]) {
                k += 1
              }
              if k > j + 7 &&
                k + 3 < n &&
                chars[k] == '.' &&
                chars[k + 1] == 'f' &&
                chars[k + 2] == '_' {
                let cname = slice_chars(chars, c_start, k)
                let fn_start = k + 1
                let mut m = k + 3
                while m < n && is_digit(chars[m]) {
                  m += 1
                }
                if m > k + 3 {
                  if m + 3 <= n &&
                    chars[m] == '_' &&
                    chars[m + 1] == 'e' &&
                    chars[m + 2] == 'h' {
                    m += 3
                  }
                  let fn_name = slice_chars(chars, fn_start, m)
                  assigns.push((sig, slot, cname, fn_name))
                  i = m
                  continue
                }
              }
            }
          }
        }
      }
    }
    i += 1
  }
  let lines : Array[String] = [
    "// Auto-generated by tools/build_split_js — wires all split chunk ESM modules into rt.fn_sig_*",
  ]
  for c in chunks {
    lines.push("import * as \{c} from \"./\{c}.mjs\";")
  }
  lines.push("")
  lines.push("export const chunks = {")
  for c in chunks {
    lines.push("  \{c},")
  }
  lines.push("};")
  lines.push("")
  lines.push("export function registerAll(rt) {")
  if assigns.length() > 0 {
    for a in assigns {
      let (sig, slot, cname, fn_name) = a
      lines.push("  rt.\{sig}[\{slot}] = \{cname}.\{fn_name};")
    }
    lines.push("}")
    lines.push("")
    (join_strings(lines, "\n"), assigns.length())
  } else if orig_reg_mbt.contains(".register_chunk(rt)") {
    for c in chunks {
      lines.push("  \{c}.register_chunk(rt);")
    }
    lines.push("}")
    lines.push("")
    (join_strings(lines, "\n"), chunks.length())
  } else {
    lines.push("}")
    lines.push("")
    (join_strings(lines, "\n"), 0)
  }
}
