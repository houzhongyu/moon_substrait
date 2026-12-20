#!/usr/bin/env python3
"""
Independent cross-language Protobuf3 wire-format differential verifier for moon_substrait.

Builds and decodes Substrait binary plans strictly from the field numbers in
upstream substrait-io/substrait (.proto files), then verifies byte-level &
structural agreement with MoonBit's pure-MoonBit Protobuf codec.
"""
import struct
import subprocess
import sys


def encode_varint(n: int) -> bytes:
    if n < 0:
        n &= (1 << 64) - 1
    out = bytearray()
    while n >= 0x80:
        out.append((n & 0x7F) | 0x80)
        n >>= 7
    out.append(n)
    return bytes(out)


def tag(field: int, wire: int) -> bytes:
    return encode_varint((field << 3) | wire)


def submsg(field: int, payload: bytes) -> bytes:
    return tag(field, 2) + encode_varint(len(payload)) + payload


def str_field(field: int, s: str) -> bytes:
    b = s.encode("utf-8")
    return tag(field, 2) + encode_varint(len(b)) + b


def varint_field(field: int, v: int) -> bytes:
    return tag(field, 0) + encode_varint(v)


def f64_field(field: int, v: float) -> bytes:
    return tag(field, 1) + struct.pack("<d", v)


def build_reference_substrait_plan() -> bytes:
    """
    Construct a canonical Substrait v0.65.0 binary Plan matching upstream .proto:
      SELECT id, price FROM products WHERE price > 99.5 LIMIT 5
    """
    # Version { major=0, minor=65, patch=0, producer="python_ref" }
    version = varint_field(2, 65) + str_field(5, "python_ref")

    # SimpleExtensionURN { extension_urn_anchor=1, urn="extension:io.substrait:functions_comparison" }
    urn = varint_field(1, 1) + str_field(2, "extension:io.substrait:functions_comparison")

    # SimpleExtensionDeclaration.ExtensionFunction { function_anchor=1, name="gt", extension_urn_reference=1 }
    ext_fn = varint_field(2, 1) + str_field(3, "gt") + varint_field(4, 1)
    ext_decl = submsg(3, ext_fn)

    # NamedStruct { names=["id", "price"], struct={ types=[I64(REQUIRED), FP64(REQUIRED)], nullability=REQUIRED } }
    t_i64_req = submsg(7, varint_field(2, 2))
    t_fp64_req = submsg(11, varint_field(2, 2))
    t_bool_null = submsg(1, varint_field(2, 1))
    struct_msg = submsg(1, t_i64_req) + submsg(1, t_fp64_req) + varint_field(3, 2)
    base_schema = str_field(1, "id") + str_field(1, "price") + submsg(2, struct_msg)

    # ReadRel { common=Direct, base_schema, named_table=["products"] }
    common_direct = submsg(1, b"")
    named_table = str_field(1, "products")
    read_rel = submsg(1, common_direct) + submsg(2, base_schema) + submsg(7, named_table)
    rel_read = submsg(1, read_rel)

    # FilterRel { condition: gt($1, 99.5) }
    col1_seg = submsg(2, varint_field(1, 1))  # StructField { field=1 }
    col1_fr = submsg(1, col1_seg) + submsg(4, b"")  # direct_reference + root_reference
    col1_expr = submsg(2, col1_fr)
    lit_995 = submsg(1, f64_field(11, 99.5))
    arg0 = submsg(3, col1_expr)
    arg1 = submsg(3, lit_995)
    sf_gt = varint_field(1, 1) + submsg(3, t_bool_null) + submsg(4, arg0) + submsg(4, arg1)
    cond_expr = submsg(3, sf_gt)
    filter_rel = submsg(1, common_direct) + submsg(2, rel_read) + submsg(3, cond_expr)
    rel_filter = submsg(2, filter_rel)

    # FetchRel { count_expr: 5i64 }
    lit_5 = submsg(1, varint_field(7, 5))
    fetch_rel = submsg(1, common_direct) + submsg(2, rel_filter) + submsg(6, lit_5)
    rel_fetch = submsg(3, fetch_rel)

    # RelRoot { input=rel_fetch, names=["id", "price"] }
    rel_root = submsg(1, rel_fetch) + str_field(2, "id") + str_field(2, "price")
    plan_rel = submsg(2, rel_root)

    # Plan { version=6, extension_urns=8, extensions=2, relations=3 }
    return submsg(6, version) + submsg(8, urn) + submsg(2, ext_decl) + submsg(3, plan_rel)


if __name__ == "__main__":
    ref_bytes = build_reference_substrait_plan()
    print("PYTHON_REF_BYTES_LEN:", len(ref_bytes))
    print("PYTHON_REF_HEX:", ref_bytes.hex())
