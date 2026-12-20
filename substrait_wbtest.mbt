// Whitebox unit tests for low-level Protobuf wire primitives, varints,
// negative two's-complement int64s, packed/unpacked repeated fields,
// legacy Substrait v0.44-0.60 wire compatibility, and unknown-field skipping.

///|
test "proto varint edge cases including negative int32 and int64" {
  let w = ProtoWriter::new()
  w.write_i32_field(1, 0, force=true)
  w.write_i32_field(2, -1, force=true)
  w.write_i32_field(3, 2147483647, force=true)
  w.write_i32_field(4, -2147483648, force=true)
  w.write_i64_field(5, -9223372036854775807L, force=true)
  w.write_i64_field(6, 9223372036854775807L, force=true)
  let r = ProtoReader::new(w.to_bytes())
  let vals : Array[Int64] = []
  while r.has_more() {
    let (_, wt) = r.read_tag()
    assert_eq(wt, 0)
    vals.push(r.read_varint().reinterpret_as_int64())
  }
  assert_eq(vals.length(), 6)
  assert_eq(vals[0], 0L)
  assert_eq(vals[1], -1L)
  assert_eq(vals[2], 2147483647L)
  assert_eq(vals[3], -2147483648L)
  assert_eq(vals[4], -9223372036854775807L)
  assert_eq(vals[5], 9223372036854775807L)
}

///|
test "proto fixed32 float and fixed64 double exact bit preservation" {
  let w = ProtoWriter::new()
  w.write_fixed32_float(1, Float::from_double(-3.25), force=true)
  w.write_fixed64_double(2, -123456.789012345, force=true)
  w.write_fixed64_double(3, 0.0, force=true)
  let r = ProtoReader::new(w.to_bytes())
  let (f1, wt1) = r.read_tag()
  assert_eq(f1, 1)
  assert_eq(wt1, 5)
  assert_eq(
    Float::reinterpret_from_uint(r.read_fixed32()),
    Float::from_double(-3.25),
  )
  let (f2, wt2) = r.read_tag()
  assert_eq(f2, 2)
  assert_eq(wt2, 1)
  assert_eq(r.read_fixed64().reinterpret_as_double(), -123456.789012345)
  let (f3, wt3) = r.read_tag()
  assert_eq(f3, 3)
  assert_eq(wt3, 1)
  assert_eq(r.read_fixed64().reinterpret_as_double(), 0.0)
}

///|
test "proto legacy Substrait v0.44 extension_uris and scalar FetchRel compatibility" {
  // Hand-craft a v0.44 wire message using:
  //   Plan.extension_uris (field 1)
  //   ExtensionFunction.extension_uri_reference (field 1)
  //   FetchRel.offset (field 3) and FetchRel.count (field 4)
  //   Unpacked Emit.output_mapping (repeated varint field 1)
  //   Unknown future Plan field 99 (length-delimited) to verify skip_field
  let w = ProtoWriter::new()
  let uri = ProtoWriter::new()
  uri.write_u32_field(1, 1U)
  uri.write_string_field(
    2, "https://github.com/substrait-io/substrait/blob/main/extensions/functions_comparison.yaml",
  )
  w.write_submsg(1, uri.to_bytes()) // legacy field 1!

  let ext = ProtoWriter::new()
  let fn_body = ProtoWriter::new()
  fn_body.write_u32_field(1, 1U) // legacy extension_uri_reference = 1!
  fn_body.write_u32_field(2, 10U)
  fn_body.write_string_field(3, "equal:i64_i64")
  ext.write_submsg(3, fn_body.to_bytes())
  w.write_submsg(2, ext.to_bytes())

  // ReadRel with unpacked Emit [1, 0]
  let rd = ProtoWriter::new()
  let common = ProtoWriter::new()
  let emit = ProtoWriter::new()
  emit.write_i32_field(1, 1, force=true) // unpacked!
  emit.write_i32_field(1, 0, force=true) // unpacked!
  common.write_submsg(2, emit.to_bytes())
  rd.write_submsg(1, common.to_bytes())
  let ns = NamedStruct::new(["a", "b"], [t_i64(), t_string()])
  rd.write_submsg(2, encode_named_struct(ns))
  let nt = ProtoWriter::new()
  nt.write_string_field(1, "legacy_tbl")
  rd.write_submsg(7, nt.to_bytes())
  let rel_read = ProtoWriter::new()
  rel_read.write_submsg(1, rd.to_bytes())

  // FetchRel with legacy int64 offset=3, count=4
  let fe = ProtoWriter::new()
  fe.write_submsg(2, rel_read.to_bytes())
  fe.write_i64_field(3, 5L) // legacy offset
  fe.write_i64_field(4, 10L) // legacy count
  let rel_fetch = ProtoWriter::new()
  rel_fetch.write_submsg(3, fe.to_bytes())

  let root = ProtoWriter::new()
  root.write_submsg(1, rel_fetch.to_bytes())
  root.write_string_field(2, "b")
  root.write_string_field(2, "a")
  let prel = ProtoWriter::new()
  prel.write_submsg(2, root.to_bytes())
  w.write_submsg(3, prel.to_bytes())

  // Unknown future field 99
  w.write_string_field(99, "future_substrait_extension_payload")

  let plan = decode_plan(w.to_bytes())
  assert_eq(plan.extension_urns.length(), 1)
  assert_eq(plan.extension_urns[0].extension_urn_anchor, 1U)
  assert_eq(plan.extensions.length(), 1)
  assert_eq(plan.function_name(10U), Some("equal:i64_i64"))
  let vres = validate_plan(plan)
  assert_true(vres.is_ok())
  assert_eq(vres.root_schemas[0], [t_string(), t_i64()])
  match plan.relations[0] {
    Root({ input: Fetch(f), .. }) => {
      assert_eq(f.offset_expr, Some(lit_i64(5L)))
      assert_eq(f.count_expr, Some(lit_i64(10L)))
    }
    _ => fail("expected FetchRel root")
  }
}

///|
test "proto decoder rejects truncated varint and invalid wire type" {
  // Unterminated varint
  let bad_varint : Bytes = b"\x08\x80\x80"
  let r1 = Some(decode_plan(bad_varint)) catch { _ => None }
  assert_true(r1 is None)
  // Wire type 7 is invalid in protobuf
  let bad_wire : Bytes = b"\x0f"
  let r2 = Some(decode_plan(bad_wire)) catch { _ => None }
  assert_true(r2 is None)
}
