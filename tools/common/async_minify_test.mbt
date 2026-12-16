///|
test "minify_js_chunk preserves async function and await calls" {
  let src =
    #|export async function f_1(rt, p_0) {
    #|  const v_1 = await rt.fn_sig_7[42](rt, p_0);
    #|  return v_1;
    #|}
    #|
  let out = @common.minify_js_chunk(src)
  assert_true(out.contains("export async function f_1("))
  assert_true(out.contains("await rt.fn_sig_7[42]("))
  assert_true(out.length() < src.length())
}
