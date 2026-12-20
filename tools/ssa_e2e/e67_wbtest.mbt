///|
test "E67 shared memory guard check catches missing JS or non-JS target guard separately" {
  let valid_shared : Array[@w2m.GeneratedFile] = [
    {
      path: "chunk_000/funcs.mbt",
      content: "rt.mem.atomic_load_i32(@rt.mem_addr(0, 0))",
    },
    { path: "rt/runtime.mbt", content: "pub const MEM_SHARED : Bool = true", },
    {
      path: "rt/moon.pkg",
      content: "\"memory_shared_js.mbt\": [\"js\"], \"memory_shared_unsupported.mbt\": [\"not\", \"js\"]",
    },
    {
      path: "rt/memory.mbt",
      content: "pub(all) struct Memory { data : FixedArray[Byte] }",
    },
    {
      path: "rt/memory_shared_js.mbt",
      content: "wasm trap: unaligned atomic\npub fn Memory::atomic_load_i32(self : Memory, addr : Int) -> Int",
    },
    {
      path: "rt/memory_shared_unsupported.mbt",
      content: "wasm trap: unaligned atomic\npub fn Memory::atomic_load_i32(self : Memory, addr : Int) -> Int",
    },
  ]
  assert_true(e2e_e67_generated_ok("E67-atomic-trap-unaligned", valid_shared))
  let missing_js : Array[@w2m.GeneratedFile] = []
  for f in valid_shared {
    if f.path == "rt/memory_shared_js.mbt" {
      missing_js.push({
        path: f.path,
        content: "pub fn Memory::atomic_load_i32(self : Memory, addr : Int) -> Int",
      })
    } else {
      missing_js.push(f)
    }
  }
  assert_false(e2e_e67_generated_ok("E67-atomic-trap-unaligned", missing_js))
  let missing_nonjs : Array[@w2m.GeneratedFile] = []
  for f in valid_shared {
    if f.path == "rt/memory_shared_unsupported.mbt" {
      missing_nonjs.push({
        path: f.path,
        content: "pub fn Memory::atomic_load_i32(self : Memory, addr : Int) -> Int",
      })
    } else {
      missing_nonjs.push(f)
    }
  }
  assert_false(e2e_e67_generated_ok("E67-atomic-trap-unaligned", missing_nonjs))
}
