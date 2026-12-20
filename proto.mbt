// Pure-MoonBit Protobuf3 wire-format encoder & decoder for Substrait plans.
// Field numbers strictly follow upstream substrait-io/substrait:
//   - substrait/plan.proto
//   - substrait/type.proto
//   - substrait/algebra.proto
//   - substrait/extensions/extensions.proto

///|
#derive(Eq, Debug)
pub suberror ProtoError {
  UnexpectedEof(Int32)
  InvalidVarint(Int32)
  InvalidWireType(Int32, Int32)
  MissingField(String)
  InvalidHex(String)
}

///|
priv struct ProtoWriter {
  buf : Buffer
}

///|
fn ProtoWriter::new() -> ProtoWriter {
  { buf: Buffer(size_hint=64), }
}

///|
fn ProtoWriter::to_bytes(self : ProtoWriter) -> Bytes {
  self.buf.to_bytes()
}

///|
fn ProtoWriter::write_varint_u64(self : ProtoWriter, val : UInt64) -> Unit {
  let mut v = val
  while v >= 0x80UL {
    self.buf.write_byte(((v & 0x7FUL) | 0x80UL).to_byte())
    v = v >> 7
  }
  self.buf.write_byte(v.to_byte())
}

///|
fn ProtoWriter::write_varint_int(self : ProtoWriter, val : Int32) -> Unit {
  self.write_varint_u64(val.to_int64().reinterpret_as_uint64())
}

///|
fn ProtoWriter::write_varint_i64(self : ProtoWriter, val : Int64) -> Unit {
  self.write_varint_u64(val.reinterpret_as_uint64())
}

///|
fn ProtoWriter::write_tag(
  self : ProtoWriter,
  field : Int32,
  wire : Int32,
) -> Unit {
  self.write_varint_u64(((field << 3) | wire).to_uint64())
}

///|
fn ProtoWriter::write_u32_field(
  self : ProtoWriter,
  field : Int32,
  val : UInt32,
  force~ : Bool = false,
) -> Unit {
  if force || val != 0U {
    self.write_tag(field, 0)
    self.write_varint_u64(val.to_uint64())
  }
}

///|
fn ProtoWriter::write_u64_field(
  self : ProtoWriter,
  field : Int32,
  val : UInt64,
  force~ : Bool = false,
) -> Unit {
  if force || val != 0UL {
    self.write_tag(field, 0)
    self.write_varint_u64(val)
  }
}

///|
fn ProtoWriter::write_i32_field(
  self : ProtoWriter,
  field : Int32,
  val : Int32,
  force~ : Bool = false,
) -> Unit {
  if force || val != 0 {
    self.write_tag(field, 0)
    self.write_varint_int(val)
  }
}

///|
fn ProtoWriter::write_i64_field(
  self : ProtoWriter,
  field : Int32,
  val : Int64,
  force~ : Bool = false,
) -> Unit {
  if force || val != 0L {
    self.write_tag(field, 0)
    self.write_varint_i64(val)
  }
}

///|
fn ProtoWriter::write_bool_field(
  self : ProtoWriter,
  field : Int32,
  val : Bool,
  force~ : Bool = false,
) -> Unit {
  if force || val {
    self.write_tag(field, 0)
    self.buf.write_byte(if val { b'\x01' } else { b'\x00' })
  }
}

///|
fn ProtoWriter::write_fixed32_float(
  self : ProtoWriter,
  field : Int32,
  val : Float,
  force~ : Bool = false,
) -> Unit {
  let bits = val.reinterpret_as_uint()
  if force || bits != 0U {
    self.write_tag(field, 5)
    self.buf.write_byte((bits & 0xFFU).to_byte())
    self.buf.write_byte(((bits >> 8) & 0xFFU).to_byte())
    self.buf.write_byte(((bits >> 16) & 0xFFU).to_byte())
    self.buf.write_byte(((bits >> 24) & 0xFFU).to_byte())
  }
}

///|
fn ProtoWriter::write_fixed64_double(
  self : ProtoWriter,
  field : Int32,
  val : Double,
  force~ : Bool = false,
) -> Unit {
  let bits = val.reinterpret_as_uint64()
  if force || bits != 0UL {
    self.write_tag(field, 1)
    for i = 0; i < 8; i = i + 1 {
      self.buf.write_byte(((bits >> (i * 8)) & 0xFFUL).to_byte())
    }
  }
}

///|
fn ProtoWriter::write_bytes_field(
  self : ProtoWriter,
  field : Int32,
  data : Bytes,
  force~ : Bool = false,
) -> Unit {
  if force || data.length() > 0 {
    self.write_tag(field, 2)
    self.write_varint_u64(data.length().to_uint64())
    self.buf.write_bytesview(data[:])
  }
}

///|
fn ProtoWriter::write_string_field(
  self : ProtoWriter,
  field : Int32,
  s : String,
  force~ : Bool = false,
) -> Unit {
  let encoded = @utf8.encode(s)
  self.write_bytes_field(field, encoded, force~)
}

///|
fn ProtoWriter::write_submsg(
  self : ProtoWriter,
  field : Int32,
  msg : Bytes,
) -> Unit {
  self.write_tag(field, 2)
  self.write_varint_u64(msg.length().to_uint64())
  self.buf.write_bytesview(msg[:])
}

///|
priv struct ProtoReader {
  data : Bytes
  mut pos : Int32
  end : Int32
}

///|
fn ProtoReader::new(data : Bytes) -> ProtoReader {
  { data, pos: 0, end: data.length(), }
}

///|
fn ProtoReader::slice(
  data : Bytes,
  start : Int32,
  length : Int32,
) -> ProtoReader raise ProtoError {
  if start < 0 || length < 0 || start + length > data.length() {
    raise UnexpectedEof(start)
  }
  { data, pos: start, end: start + length, }
}

///|
fn ProtoReader::has_more(self : ProtoReader) -> Bool {
  self.pos < self.end
}

///|
fn ProtoReader::read_byte(self : ProtoReader) -> Byte raise ProtoError {
  if self.pos >= self.end {
    raise UnexpectedEof(self.pos)
  }
  let b = self.data[self.pos]
  self.pos += 1
  b
}

///|
fn ProtoReader::read_varint(self : ProtoReader) -> UInt64 raise ProtoError {
  let mut result = 0UL
  let mut shift = 0
  while true {
    if shift >= 64 {
      raise InvalidVarint(self.pos)
    }
    let b = self.read_byte().to_uint64()
    result = result | ((b & 0x7FUL) << shift)
    if (b & 0x80UL) == 0UL {
      return result
    }
    shift += 7
  }
  result
}

///|
fn ProtoReader::read_tag(self : ProtoReader) -> (Int32, Int32) raise ProtoError {
  let tag = self.read_varint()
  let field = (tag >> 3).to_int()
  let wire = (tag & 7UL).to_int()
  (field, wire)
}

///|
fn ProtoReader::read_fixed32(self : ProtoReader) -> UInt32 raise ProtoError {
  if self.pos + 4 > self.end {
    raise UnexpectedEof(self.pos)
  }
  let b0 = self.data[self.pos].to_uint()
  let b1 = self.data[self.pos + 1].to_uint()
  let b2 = self.data[self.pos + 2].to_uint()
  let b3 = self.data[self.pos + 3].to_uint()
  self.pos += 4
  b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
}

///|
fn ProtoReader::read_fixed64(self : ProtoReader) -> UInt64 raise ProtoError {
  if self.pos + 8 > self.end {
    raise UnexpectedEof(self.pos)
  }
  let mut v = 0UL
  for i = 0; i < 8; i = i + 1 {
    v = v | (self.data[self.pos + i].to_uint64() << (i * 8))
  }
  self.pos += 8
  v
}

///|
fn ProtoReader::read_bytes(self : ProtoReader) -> Bytes raise ProtoError {
  let len = self.read_varint().to_int()
  if len < 0 || self.pos + len > self.end {
    raise UnexpectedEof(self.pos)
  }
  let buf = Buffer(size_hint=len)
  for i = 0; i < len; i = i + 1 {
    buf.write_byte(self.data[self.pos + i])
  }
  self.pos += len
  buf.to_bytes()
}

///|
fn ProtoReader::read_submsg(self : ProtoReader) -> ProtoReader raise ProtoError {
  let len = self.read_varint().to_int()
  let sub = ProtoReader::slice(self.data, self.pos, len)
  self.pos += len
  sub
}

///|
fn ProtoReader::read_string(self : ProtoReader) -> String raise ProtoError {
  let raw = self.read_bytes()
  @utf8.decode_lossy(raw[:])
}

///|
fn ProtoReader::skip_field(
  self : ProtoReader,
  wire : Int32,
) -> Unit raise ProtoError {
  match wire {
    0 => {
      let _ = self.read_varint()
    }
    1 => {
      let _ = self.read_fixed64()
    }
    2 => {
      let len = self.read_varint().to_int()
      if len < 0 || self.pos + len > self.end {
        raise UnexpectedEof(self.pos)
      }
      self.pos += len
    }
    5 => {
      let _ = self.read_fixed32()
    }
    _ => raise InvalidWireType(self.pos, wire)
  }
}

///|
fn encode_simple_type_body(n : Nullability) -> Bytes {
  let w = ProtoWriter::new()
  w.write_i32_field(2, n.to_proto_int())
  w.to_bytes()
}

///|
fn decode_simple_type_nullability(
  r : ProtoReader,
) -> Nullability raise ProtoError {
  let mut n : Nullability = Unspecified
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if f == 2 && wt == 0 {
      n = Nullability::from_proto_int(r.read_varint().to_int())
    } else {
      r.skip_field(wt)
    }
  }
  n
}

///|
pub fn encode_type(ty : Type) -> Bytes {
  let w = ProtoWriter::new()
  match ty {
    Bool(n) => w.write_submsg(1, encode_simple_type_body(n))
    I8(n) => w.write_submsg(2, encode_simple_type_body(n))
    I16(n) => w.write_submsg(3, encode_simple_type_body(n))
    I32(n) => w.write_submsg(5, encode_simple_type_body(n))
    I64(n) => w.write_submsg(7, encode_simple_type_body(n))
    Fp32(n) => w.write_submsg(10, encode_simple_type_body(n))
    Fp64(n) => w.write_submsg(11, encode_simple_type_body(n))
    Str(n) => w.write_submsg(12, encode_simple_type_body(n))
    Binary(n) => w.write_submsg(13, encode_simple_type_body(n))
    Date(n) => w.write_submsg(16, encode_simple_type_body(n))
    Decimal(p, s, n) => {
      let b = ProtoWriter::new()
      b.write_i32_field(1, s)
      b.write_i32_field(2, p)
      b.write_i32_field(4, n.to_proto_int())
      w.write_submsg(24, b.to_bytes())
    }
    Timestamp(p, n) => {
      let b = ProtoWriter::new()
      b.write_i32_field(1, p)
      b.write_i32_field(3, n.to_proto_int())
      w.write_submsg(33, b.to_bytes())
    }
    TimestampTz(p, n) => {
      let b = ProtoWriter::new()
      b.write_i32_field(1, p)
      b.write_i32_field(3, n.to_proto_int())
      w.write_submsg(34, b.to_bytes())
    }
    Struct(fs, n) => {
      let b = ProtoWriter::new()
      for f in fs {
        b.write_submsg(1, encode_type(f))
      }
      b.write_i32_field(3, n.to_proto_int())
      w.write_submsg(25, b.to_bytes())
    }
    List(el, n) => {
      let b = ProtoWriter::new()
      b.write_submsg(1, encode_type(el))
      b.write_i32_field(3, n.to_proto_int())
      w.write_submsg(27, b.to_bytes())
    }
    Map(k, v, n) => {
      let b = ProtoWriter::new()
      b.write_submsg(1, encode_type(k))
      b.write_submsg(2, encode_type(v))
      b.write_i32_field(4, n.to_proto_int())
      w.write_submsg(28, b.to_bytes())
    }
    UserDefined(ref_id, n) => {
      let b = ProtoWriter::new()
      b.write_u32_field(1, ref_id)
      b.write_i32_field(3, n.to_proto_int())
      w.write_submsg(30, b.to_bytes())
    }
  }
  w.to_bytes()
}

///|
fn decode_type_reader(r : ProtoReader) -> Type raise ProtoError {
  let mut result : Type? = None
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if wt != 2 {
      r.skip_field(wt)
      continue
    }
    let sub = r.read_submsg()
    match f {
      1 => result = Some(Bool(decode_simple_type_nullability(sub)))
      2 => result = Some(I8(decode_simple_type_nullability(sub)))
      3 => result = Some(I16(decode_simple_type_nullability(sub)))
      5 => result = Some(I32(decode_simple_type_nullability(sub)))
      7 => result = Some(I64(decode_simple_type_nullability(sub)))
      10 => result = Some(Fp32(decode_simple_type_nullability(sub)))
      11 => result = Some(Fp64(decode_simple_type_nullability(sub)))
      12 => result = Some(Str(decode_simple_type_nullability(sub)))
      13 => result = Some(Binary(decode_simple_type_nullability(sub)))
      16 => result = Some(Date(decode_simple_type_nullability(sub)))
      24 => {
        let mut scale = 0
        let mut prec = 0
        let mut n : Nullability = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if swt == 0 {
            let v = sub.read_varint().to_int()
            if sf == 1 {
              scale = v
            } else if sf == 2 {
              prec = v
            } else if sf == 4 {
              n = Nullability::from_proto_int(v)
            }
          } else {
            sub.skip_field(swt)
          }
        }
        result = Some(Decimal(prec, scale, n))
      }
      25 => {
        let types : Array[Type] = []
        let mut n : Nullability = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            types.push(decode_type_reader(sub.read_submsg()))
          } else if sf == 3 && swt == 0 {
            n = Nullability::from_proto_int(sub.read_varint().to_int())
          } else {
            sub.skip_field(swt)
          }
        }
        result = Some(Struct(types, n))
      }
      27 => {
        let mut el : Type = I64(Nullable)
        let mut n : Nullability = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            el = decode_type_reader(sub.read_submsg())
          } else if sf == 3 && swt == 0 {
            n = Nullability::from_proto_int(sub.read_varint().to_int())
          } else {
            sub.skip_field(swt)
          }
        }
        result = Some(List(el, n))
      }
      28 => {
        let mut k : Type = Str(Required)
        let mut v : Type = Str(Nullable)
        let mut n : Nullability = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            k = decode_type_reader(sub.read_submsg())
          } else if sf == 2 && swt == 2 {
            v = decode_type_reader(sub.read_submsg())
          } else if sf == 4 && swt == 0 {
            n = Nullability::from_proto_int(sub.read_varint().to_int())
          } else {
            sub.skip_field(swt)
          }
        }
        result = Some(Map(k, v, n))
      }
      30 => {
        let mut ref_id = 0U
        let mut n : Nullability = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 0 {
            ref_id = sub.read_varint().to_uint()
          } else if sf == 3 && swt == 0 {
            n = Nullability::from_proto_int(sub.read_varint().to_int())
          } else {
            sub.skip_field(swt)
          }
        }
        result = Some(UserDefined(ref_id, n))
      }
      33 | 34 => {
        let mut prec = 6
        let mut n : Nullability = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 0 {
            prec = sub.read_varint().to_int()
          } else if sf == 3 && swt == 0 {
            n = Nullability::from_proto_int(sub.read_varint().to_int())
          } else {
            sub.skip_field(swt)
          }
        }
        result = Some(
          if f == 33 {
            Timestamp(prec, n)
          } else {
            TimestampTz(prec, n)
          },
        )
      }
      _ => ()
    }
  }
  match result {
    Some(t) => t
    None => raise MissingField("Type.kind")
  }
}

///|
pub fn decode_type(bytes : Bytes) -> Type raise ProtoError {
  decode_type_reader(ProtoReader::new(bytes))
}

///|
fn encode_named_struct(ns : NamedStruct) -> Bytes {
  let w = ProtoWriter::new()
  for name in ns.names {
    w.write_string_field(1, name, force=true)
  }
  let sw = ProtoWriter::new()
  for ty in ns.types {
    sw.write_submsg(1, encode_type(ty))
  }
  sw.write_i32_field(3, ns.nullability.to_proto_int())
  w.write_submsg(2, sw.to_bytes())
  w.to_bytes()
}

///|
fn decode_named_struct(r : ProtoReader) -> NamedStruct raise ProtoError {
  let names : Array[String] = []
  let types : Array[Type] = []
  let mut nullability : Nullability = Required
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if f == 1 && wt == 2 {
      names.push(r.read_string())
    } else if f == 2 && wt == 2 {
      let sub = r.read_submsg()
      while sub.has_more() {
        let (sf, swt) = sub.read_tag()
        if sf == 1 && swt == 2 {
          types.push(decode_type_reader(sub.read_submsg()))
        } else if sf == 3 && swt == 0 {
          nullability = Nullability::from_proto_int(sub.read_varint().to_int())
        } else {
          sub.skip_field(swt)
        }
      }
    } else {
      r.skip_field(wt)
    }
  }
  { names, types, nullability, }
}

///|
fn encode_literal(lit : Literal) -> Bytes {
  let w = ProtoWriter::new()
  match lit.value {
    Bool(v) => w.write_bool_field(1, v, force=true)
    I8(v) => w.write_i32_field(2, v, force=true)
    I16(v) => w.write_i32_field(3, v, force=true)
    I32(v) => w.write_i32_field(5, v, force=true)
    I64(v) => w.write_i64_field(7, v, force=true)
    Fp32(v) => w.write_fixed32_float(10, v, force=true)
    Fp64(v) => w.write_fixed64_double(11, v, force=true)
    Str(s) => w.write_string_field(12, s, force=true)
    Binary(b) => w.write_bytes_field(13, b, force=true)
    Date(d) => w.write_i32_field(16, d, force=true)
    Timestamp(p, v) => {
      let sw = ProtoWriter::new()
      sw.write_i32_field(1, p)
      sw.write_i64_field(2, v, force=true)
      w.write_submsg(34, sw.to_bytes())
    }
    TimestampTz(p, v) => {
      let sw = ProtoWriter::new()
      sw.write_i32_field(1, p)
      sw.write_i64_field(2, v, force=true)
      w.write_submsg(35, sw.to_bytes())
    }
    Null(ty) => w.write_submsg(29, encode_type(ty))
    Struct(fs) => {
      let sw = ProtoWriter::new()
      for f in fs {
        sw.write_submsg(1, encode_literal(f))
      }
      w.write_submsg(25, sw.to_bytes())
    }
    List(vs) => {
      let sw = ProtoWriter::new()
      for v in vs {
        sw.write_submsg(1, encode_literal(v))
      }
      w.write_submsg(30, sw.to_bytes())
    }
    EmptyList(el) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_type(el))
      sw.write_i32_field(3, Nullability::Required.to_proto_int())
      w.write_submsg(31, sw.to_bytes())
    }
  }
  match lit.value {
    Null(_) | EmptyList(_) => ()
    _ => w.write_bool_field(50, lit.nullable)
  }
  w.to_bytes()
}

///|
fn decode_literal(r : ProtoReader) -> Literal raise ProtoError {
  let mut val : LiteralValue? = None
  let mut nullable = false
  while r.has_more() {
    let (f, wt) = r.read_tag()
    match (f, wt) {
      (1, 0) => val = Some(Bool(r.read_varint() != 0UL))
      (2, 0) => val = Some(I8(r.read_varint().to_int()))
      (3, 0) => val = Some(I16(r.read_varint().to_int()))
      (5, 0) => val = Some(I32(r.read_varint().to_int()))
      (7, 0) => val = Some(I64(r.read_varint().reinterpret_as_int64()))
      (10, 5) =>
        val = Some(Fp32(Float::reinterpret_from_uint(r.read_fixed32())))
      (11, 1) => val = Some(Fp64(r.read_fixed64().reinterpret_as_double()))
      (12, 2) => val = Some(Str(r.read_string()))
      (13, 2) => val = Some(Binary(r.read_bytes()))
      (16, 0) => val = Some(Date(r.read_varint().to_int()))
      (25, 2) => {
        let sub = r.read_submsg()
        let fs : Array[Literal] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            fs.push(decode_literal(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        val = Some(Struct(fs))
      }
      (29, 2) => {
        val = Some(Null(decode_type_reader(r.read_submsg())))
        nullable = true
      }
      (30, 2) => {
        let sub = r.read_submsg()
        let vs : Array[Literal] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            vs.push(decode_literal(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        val = Some(List(vs))
      }
      (31, 2) => {
        let sub = r.read_submsg()
        let mut el : Type = I64(Nullable)
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            el = decode_type_reader(sub.read_submsg())
          } else {
            sub.skip_field(swt)
          }
        }
        val = Some(EmptyList(el))
      }
      (34, 2) | (35, 2) => {
        let sub = r.read_submsg()
        let mut prec = 6
        let mut tv = 0L
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 0 {
            prec = sub.read_varint().to_int()
          } else if sf == 2 && swt == 0 {
            tv = sub.read_varint().reinterpret_as_int64()
          } else {
            sub.skip_field(swt)
          }
        }
        val = Some(
          if f == 34 {
            Timestamp(prec, tv)
          } else {
            TimestampTz(prec, tv)
          },
        )
      }
      (50, 0) => nullable = r.read_varint() != 0UL
      _ => r.skip_field(wt)
    }
  }
  match val {
    Some(v) => { value: v, nullable, }
    None => raise MissingField("Literal.literal_type")
  }
}

///|
fn encode_ref_segment(seg : ReferenceSegment) -> Bytes {
  let w = ProtoWriter::new()
  match seg {
    MapKey(k, child) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_literal(k))
      match child {
        Some(c) => sw.write_submsg(2, encode_ref_segment(c))
        None => ()
      }
      w.write_submsg(1, sw.to_bytes())
    }
    StructField(idx, child) => {
      let sw = ProtoWriter::new()
      sw.write_i32_field(1, idx)
      match child {
        Some(c) => sw.write_submsg(2, encode_ref_segment(c))
        None => ()
      }
      w.write_submsg(2, sw.to_bytes())
    }
    ListElement(off, child) => {
      let sw = ProtoWriter::new()
      sw.write_i32_field(1, off)
      match child {
        Some(c) => sw.write_submsg(2, encode_ref_segment(c))
        None => ()
      }
      w.write_submsg(3, sw.to_bytes())
    }
  }
  w.to_bytes()
}

///|
fn decode_ref_segment(r : ProtoReader) -> ReferenceSegment raise ProtoError {
  let mut seg : ReferenceSegment? = None
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if wt != 2 {
      r.skip_field(wt)
      continue
    }
    let sub = r.read_submsg()
    match f {
      1 => {
        let mut key : Literal? = None
        let mut child : ReferenceSegment? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            key = Some(decode_literal(sub.read_submsg()))
          } else if sf == 2 && swt == 2 {
            child = Some(decode_ref_segment(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        match key {
          Some(k) => seg = Some(MapKey(k, child))
          None => raise MissingField("MapKey.map_key")
        }
      }
      2 => {
        let mut idx = 0
        let mut child : ReferenceSegment? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 0 {
            idx = sub.read_varint().to_int()
          } else if sf == 2 && swt == 2 {
            child = Some(decode_ref_segment(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        seg = Some(StructField(idx, child))
      }
      3 => {
        let mut off = 0
        let mut child : ReferenceSegment? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 0 {
            off = sub.read_varint().to_int()
          } else if sf == 2 && swt == 2 {
            child = Some(decode_ref_segment(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        seg = Some(ListElement(off, child))
      }
      _ => ()
    }
  }
  match seg {
    Some(s) => s
    None => raise MissingField("ReferenceSegment.reference_type")
  }
}

///|
fn encode_func_arg(arg : FunctionArgument) -> Bytes {
  let w = ProtoWriter::new()
  match arg {
    EnumArg(s) => w.write_string_field(1, s, force=true)
    TypeArg(t) => w.write_submsg(2, encode_type(t))
    Value(e) => w.write_submsg(3, encode_expr(e))
  }
  w.to_bytes()
}

///|
fn decode_func_arg(r : ProtoReader) -> FunctionArgument raise ProtoError {
  let mut arg : FunctionArgument? = None
  while r.has_more() {
    let (f, wt) = r.read_tag()
    match (f, wt) {
      (1, 2) => arg = Some(EnumArg(r.read_string()))
      (2, 2) => arg = Some(TypeArg(decode_type_reader(r.read_submsg())))
      (3, 2) => arg = Some(Value(decode_expr_reader(r.read_submsg())))
      _ => r.skip_field(wt)
    }
  }
  match arg {
    Some(a) => a
    None => raise MissingField("FunctionArgument.arg_type")
  }
}

///|
fn encode_func_option(opt : FunctionOption) -> Bytes {
  let w = ProtoWriter::new()
  w.write_string_field(1, opt.name)
  for p in opt.preference {
    w.write_string_field(2, p, force=true)
  }
  w.to_bytes()
}

///|
fn decode_func_option(r : ProtoReader) -> FunctionOption raise ProtoError {
  let mut name = ""
  let pref : Array[String] = []
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if f == 1 && wt == 2 {
      name = r.read_string()
    } else if f == 2 && wt == 2 {
      pref.push(r.read_string())
    } else {
      r.skip_field(wt)
    }
  }
  { name, preference: pref, }
}

///|
pub fn encode_expr(expr : Expression) -> Bytes {
  let w = ProtoWriter::new()
  match expr {
    Literal(lit) => w.write_submsg(1, encode_literal(lit))
    Selection(fr) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_ref_segment(fr.segment))
      match fr.root {
        RootReference => sw.write_submsg(4, b"")
        OuterReference(steps) => {
          let ow = ProtoWriter::new()
          ow.write_u32_field(1, steps)
          sw.write_submsg(5, ow.to_bytes())
        }
        ExprRoot(e) => sw.write_submsg(3, encode_expr(e))
      }
      w.write_submsg(2, sw.to_bytes())
    }
    ScalarFunction(sf) => {
      let sw = ProtoWriter::new()
      sw.write_u32_field(1, sf.function_reference)
      sw.write_submsg(3, encode_type(sf.output_type))
      for a in sf.arguments {
        sw.write_submsg(4, encode_func_arg(a))
      }
      for opt in sf.options {
        sw.write_submsg(5, encode_func_option(opt))
      }
      w.write_submsg(3, sw.to_bytes())
    }
    IfThen(it) => {
      let sw = ProtoWriter::new()
      for cl in it.ifs {
        let cw = ProtoWriter::new()
        cw.write_submsg(1, encode_expr(cl.if_expr))
        cw.write_submsg(2, encode_expr(cl.then_expr))
        sw.write_submsg(1, cw.to_bytes())
      }
      sw.write_submsg(2, encode_expr(it.else_expr))
      w.write_submsg(6, sw.to_bytes())
    }
    SingularOrList(sol) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_expr(sol.value))
      for o in sol.options {
        sw.write_submsg(2, encode_expr(o))
      }
      w.write_submsg(8, sw.to_bytes())
    }
    Cast(c) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_type(c.target_type))
      sw.write_submsg(2, encode_expr(c.input))
      sw.write_i32_field(3, c.failure_behavior.to_proto_int())
      w.write_submsg(11, sw.to_bytes())
    }
  }
  w.to_bytes()
}

///|
fn decode_expr_reader(r : ProtoReader) -> Expression raise ProtoError {
  let mut result : Expression? = None
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if wt != 2 {
      r.skip_field(wt)
      continue
    }
    let sub = r.read_submsg()
    match f {
      1 => result = Some(Literal(decode_literal(sub)))
      2 => {
        let mut seg : ReferenceSegment? = None
        let mut root : ReferenceRoot = RootReference
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            seg = Some(decode_ref_segment(sub.read_submsg()))
          } else if sf == 3 && swt == 2 {
            root = ExprRoot(decode_expr_reader(sub.read_submsg()))
          } else if sf == 4 && swt == 2 {
            let _ = sub.read_submsg()
            root = RootReference
          } else if sf == 5 && swt == 2 {
            let osub = sub.read_submsg()
            let mut steps = 1U
            while osub.has_more() {
              let (of, owt) = osub.read_tag()
              if (of == 1 || of == 2) && owt == 0 {
                steps = osub.read_varint().to_uint()
              } else {
                osub.skip_field(owt)
              }
            }
            root = OuterReference(steps)
          } else {
            sub.skip_field(swt)
          }
        }
        match seg {
          Some(s) => result = Some(Selection({ segment: s, root, }))
          None => raise MissingField("FieldReference.direct_reference")
        }
      }
      3 => {
        let mut func_ref = 0U
        let mut out_ty : Type = I64(Nullable)
        let args : Array[FunctionArgument] = []
        let opts : Array[FunctionOption] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 0) => func_ref = sub.read_varint().to_uint()
            (3, 2) => out_ty = decode_type_reader(sub.read_submsg())
            (4, 2) => args.push(decode_func_arg(sub.read_submsg()))
            (5, 2) => opts.push(decode_func_option(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        result = Some(
          ScalarFunction({
            function_reference: func_ref,
            arguments: args,
            options: opts,
            output_type: out_ty,
          }),
        )
      }
      6 => {
        let ifs : Array[IfClause] = []
        let mut else_expr : Expression? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            let csub = sub.read_submsg()
            let mut ie : Expression? = None
            let mut te : Expression? = None
            while csub.has_more() {
              let (cf, cwt) = csub.read_tag()
              if cf == 1 && cwt == 2 {
                ie = Some(decode_expr_reader(csub.read_submsg()))
              } else if cf == 2 && cwt == 2 {
                te = Some(decode_expr_reader(csub.read_submsg()))
              } else {
                csub.skip_field(cwt)
              }
            }
            match (ie, te) {
              (Some(i), Some(t)) => ifs.push({ if_expr: i, then_expr: t, })
              _ => raise MissingField("IfClause.if/then")
            }
          } else if sf == 2 && swt == 2 {
            else_expr = Some(decode_expr_reader(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        match else_expr {
          Some(ee) => result = Some(IfThen({ ifs, else_expr: ee, }))
          None => raise MissingField("IfThen.else")
        }
      }
      8 => {
        let mut val : Expression? = None
        let opts : Array[Expression] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            val = Some(decode_expr_reader(sub.read_submsg()))
          } else if sf == 2 && swt == 2 {
            opts.push(decode_expr_reader(sub.read_submsg()))
          } else {
            sub.skip_field(swt)
          }
        }
        match val {
          Some(v) => result = Some(SingularOrList({ value: v, options: opts, }))
          None => raise MissingField("SingularOrList.value")
        }
      }
      11 => {
        let mut ty : Type? = None
        let mut inp : Expression? = None
        let mut fb : FailureBehavior = Unspecified
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            ty = Some(decode_type_reader(sub.read_submsg()))
          } else if sf == 2 && swt == 2 {
            inp = Some(decode_expr_reader(sub.read_submsg()))
          } else if sf == 3 && swt == 0 {
            fb = FailureBehavior::from_proto_int(sub.read_varint().to_int())
          } else {
            sub.skip_field(swt)
          }
        }
        match (ty, inp) {
          (Some(t), Some(e)) =>
            result = Some(
              Cast({ target_type: t, input: e, failure_behavior: fb, }),
            )
          _ => raise MissingField("Cast.type/input")
        }
      }
      _ => ()
    }
  }
  match result {
    Some(e) => e
    None => raise MissingField("Expression.rex_type")
  }
}

///|
pub fn decode_expr(bytes : Bytes) -> Expression raise ProtoError {
  decode_expr_reader(ProtoReader::new(bytes))
}

///|
fn encode_sort_field(sf : SortField) -> Bytes {
  let w = ProtoWriter::new()
  w.write_submsg(1, encode_expr(sf.expr))
  w.write_i32_field(2, sf.direction.to_proto_int(), force=true)
  w.to_bytes()
}

///|
fn decode_sort_field(r : ProtoReader) -> SortField raise ProtoError {
  let mut expr : Expression? = None
  let mut dir : SortDirection = AscNullsLast
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if f == 1 && wt == 2 {
      expr = Some(decode_expr_reader(r.read_submsg()))
    } else if f == 2 && wt == 0 {
      dir = SortDirection::from_proto_int(r.read_varint().to_int())
    } else {
      r.skip_field(wt)
    }
  }
  match expr {
    Some(e) => { expr: e, direction: dir, }
    None => raise MissingField("SortField.expr")
  }
}

///|
fn encode_agg_func(af : AggregateFunction) -> Bytes {
  let w = ProtoWriter::new()
  w.write_u32_field(1, af.function_reference)
  for s in af.sorts {
    w.write_submsg(3, encode_sort_field(s))
  }
  w.write_i32_field(4, af.phase.to_proto_int())
  w.write_submsg(5, encode_type(af.output_type))
  w.write_i32_field(6, af.invocation.to_proto_int())
  for a in af.arguments {
    w.write_submsg(7, encode_func_arg(a))
  }
  for o in af.options {
    w.write_submsg(8, encode_func_option(o))
  }
  w.to_bytes()
}

///|
fn decode_agg_func(r : ProtoReader) -> AggregateFunction raise ProtoError {
  let mut fref = 0U
  let sorts : Array[SortField] = []
  let mut phase : AggregationPhase = InitialToResult
  let mut out_ty : Type = I64(Nullable)
  let mut inv : AggregationInvocation = All
  let args : Array[FunctionArgument] = []
  let opts : Array[FunctionOption] = []
  while r.has_more() {
    let (f, wt) = r.read_tag()
    match (f, wt) {
      (1, 0) => fref = r.read_varint().to_uint()
      (3, 2) => sorts.push(decode_sort_field(r.read_submsg()))
      (4, 0) =>
        phase = AggregationPhase::from_proto_int(r.read_varint().to_int())
      (5, 2) => out_ty = decode_type_reader(r.read_submsg())
      (6, 0) =>
        inv = AggregationInvocation::from_proto_int(r.read_varint().to_int())
      (7, 2) => args.push(decode_func_arg(r.read_submsg()))
      (8, 2) => opts.push(decode_func_option(r.read_submsg()))
      _ => r.skip_field(wt)
    }
  }
  {
    function_reference: fref,
    arguments: args,
    options: opts,
    sorts,
    phase,
    invocation: inv,
    output_type: out_ty,
  }
}

///|
fn encode_rel_common(c : RelCommon) -> Bytes {
  let w = ProtoWriter::new()
  match c.emit_kind {
    Direct => w.write_submsg(1, b"")
    Emit(mapping) => {
      let ew = ProtoWriter::new()
      if mapping.length() > 0 {
        let packed = ProtoWriter::new()
        for m in mapping {
          packed.write_varint_int(m)
        }
        ew.write_submsg(1, packed.to_bytes())
      }
      w.write_submsg(2, ew.to_bytes())
    }
  }
  match c.hint {
    Some(h) => {
      let hw = ProtoWriter::new()
      match h.row_count {
        Some(rc) => {
          let st = ProtoWriter::new()
          st.write_fixed64_double(1, rc, force=true)
          hw.write_submsg(1, st.to_bytes())
        }
        None => ()
      }
      hw.write_string_field(3, h.alias_name)
      for n in h.output_names {
        hw.write_string_field(4, n, force=true)
      }
      w.write_submsg(3, hw.to_bytes())
    }
    None => ()
  }
  w.to_bytes()
}

///|
fn decode_rel_common(r : ProtoReader) -> RelCommon raise ProtoError {
  let mut emit_kind : EmitKind = Direct
  let mut hint : RelHint? = None
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if f == 1 && wt == 2 {
      let _ = r.read_submsg()
      emit_kind = Direct
    } else if f == 2 && wt == 2 {
      let sub = r.read_submsg()
      let mapping : Array[Int32] = []
      while sub.has_more() {
        let (sf, swt) = sub.read_tag()
        if sf == 1 && swt == 0 {
          mapping.push(sub.read_varint().to_int())
        } else if sf == 1 && swt == 2 {
          let p = sub.read_submsg()
          while p.has_more() {
            mapping.push(p.read_varint().to_int())
          }
        } else {
          sub.skip_field(swt)
        }
      }
      emit_kind = Emit(mapping)
    } else if f == 3 && wt == 2 {
      let sub = r.read_submsg()
      let mut alias_name = ""
      let output_names : Array[String] = []
      let mut row_count : Double? = None
      while sub.has_more() {
        let (sf, swt) = sub.read_tag()
        if sf == 1 && swt == 2 {
          let ssub = sub.read_submsg()
          while ssub.has_more() {
            let (stf, stwt) = ssub.read_tag()
            if stf == 1 && stwt == 1 {
              row_count = Some(ssub.read_fixed64().reinterpret_as_double())
            } else {
              ssub.skip_field(stwt)
            }
          }
        } else if sf == 3 && swt == 2 {
          alias_name = sub.read_string()
        } else if sf == 4 && swt == 2 {
          output_names.push(sub.read_string())
        } else {
          sub.skip_field(swt)
        }
      }
      hint = Some({ alias_name, output_names, row_count, })
    } else {
      r.skip_field(wt)
    }
  }
  { emit_kind, hint, }
}

///|
pub fn encode_rel(rel : Rel) -> Bytes {
  let w = ProtoWriter::new()
  match rel {
    Read(rd) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(rd.common))
      sw.write_submsg(2, encode_named_struct(rd.base_schema))
      match rd.filter {
        Some(f) => sw.write_submsg(3, encode_expr(f))
        None => ()
      }
      match rd.read_type {
        VirtualTable(rows) => {
          let vw = ProtoWriter::new()
          for row in rows {
            let rw = ProtoWriter::new()
            for e in row {
              rw.write_submsg(1, encode_expr(e))
            }
            vw.write_submsg(2, rw.to_bytes())
          }
          sw.write_submsg(5, vw.to_bytes())
        }
        LocalFiles(items) => {
          let lw = ProtoWriter::new()
          for item in items {
            let iw = ProtoWriter::new()
            iw.write_string_field(3, item.uri_file, force=true)
            iw.write_u64_field(6, item.partition_index)
            iw.write_u64_field(7, item.start)
            iw.write_u64_field(8, item.length)
            match item.format {
              Parquet => iw.write_submsg(9, b"")
              Arrow => iw.write_submsg(10, b"")
              Orc => iw.write_submsg(11, b"")
              Text(delim) => {
                let tw = ProtoWriter::new()
                tw.write_string_field(1, delim)
                iw.write_submsg(14, tw.to_bytes())
              }
            }
            lw.write_submsg(1, iw.to_bytes())
          }
          sw.write_submsg(6, lw.to_bytes())
        }
        NamedTable(names) => {
          let nw = ProtoWriter::new()
          for n in names {
            nw.write_string_field(1, n, force=true)
          }
          sw.write_submsg(7, nw.to_bytes())
        }
      }
      w.write_submsg(1, sw.to_bytes())
    }
    Filter(fl) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(fl.common))
      sw.write_submsg(2, encode_rel(fl.input))
      sw.write_submsg(3, encode_expr(fl.condition))
      w.write_submsg(2, sw.to_bytes())
    }
    Fetch(fe) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(fe.common))
      sw.write_submsg(2, encode_rel(fe.input))
      match fe.offset_expr {
        Some(e) => sw.write_submsg(5, encode_expr(e))
        None => ()
      }
      match fe.count_expr {
        Some(e) => sw.write_submsg(6, encode_expr(e))
        None => ()
      }
      w.write_submsg(3, sw.to_bytes())
    }
    Aggregate(ag) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(ag.common))
      sw.write_submsg(2, encode_rel(ag.input))
      for g in ag.groupings {
        let gw = ProtoWriter::new()
        if g.expression_references.length() > 0 {
          let packed = ProtoWriter::new()
          for idx in g.expression_references {
            packed.write_varint_u64(idx.to_uint64())
          }
          gw.write_submsg(2, packed.to_bytes())
        }
        sw.write_submsg(3, gw.to_bytes())
      }
      for m in ag.measures {
        let mw = ProtoWriter::new()
        mw.write_submsg(1, encode_agg_func(m.measure))
        match m.filter {
          Some(f) => mw.write_submsg(2, encode_expr(f))
          None => ()
        }
        sw.write_submsg(4, mw.to_bytes())
      }
      for ge in ag.grouping_expressions {
        sw.write_submsg(5, encode_expr(ge))
      }
      w.write_submsg(4, sw.to_bytes())
    }
    Sort(so) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(so.common))
      sw.write_submsg(2, encode_rel(so.input))
      for s in so.sorts {
        sw.write_submsg(3, encode_sort_field(s))
      }
      w.write_submsg(5, sw.to_bytes())
    }
    Join(jn) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(jn.common))
      sw.write_submsg(2, encode_rel(jn.left))
      sw.write_submsg(3, encode_rel(jn.right))
      match jn.expression {
        Some(e) => sw.write_submsg(4, encode_expr(e))
        None => ()
      }
      match jn.post_join_filter {
        Some(e) => sw.write_submsg(5, encode_expr(e))
        None => ()
      }
      sw.write_i32_field(6, jn.join_type.to_proto_int())
      w.write_submsg(6, sw.to_bytes())
    }
    Project(pr) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(pr.common))
      sw.write_submsg(2, encode_rel(pr.input))
      for e in pr.expressions {
        sw.write_submsg(3, encode_expr(e))
      }
      w.write_submsg(7, sw.to_bytes())
    }
    Set(st) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(st.common))
      for inp in st.inputs {
        sw.write_submsg(2, encode_rel(inp))
      }
      sw.write_i32_field(3, st.op.to_proto_int())
      w.write_submsg(8, sw.to_bytes())
    }
    Cross(cr) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(cr.common))
      sw.write_submsg(2, encode_rel(cr.left))
      sw.write_submsg(3, encode_rel(cr.right))
      w.write_submsg(12, sw.to_bytes())
    }
    TopN(tn) => {
      let sw = ProtoWriter::new()
      sw.write_submsg(1, encode_rel_common(tn.common))
      sw.write_submsg(2, encode_rel(tn.input))
      for s in tn.sorts {
        sw.write_submsg(3, encode_sort_field(s))
      }
      match tn.offset {
        Some(e) => sw.write_submsg(4, encode_expr(e))
        None => ()
      }
      match tn.count {
        Some(e) => sw.write_submsg(5, encode_expr(e))
        None => ()
      }
      sw.write_i32_field(6, tn.mode.to_proto_int())
      w.write_submsg(23, sw.to_bytes())
    }
  }
  w.to_bytes()
}

///|
fn decode_rel_reader(r : ProtoReader) -> Rel raise ProtoError {
  let mut result : Rel? = None
  while r.has_more() {
    let (f, wt) = r.read_tag()
    if wt != 2 {
      r.skip_field(wt)
      continue
    }
    let sub = r.read_submsg()
    match f {
      1 => {
        let mut common = RelCommon::direct()
        let mut base_schema = NamedStruct::new([], [])
        let mut filter : Expression? = None
        let mut read_type : ReadType = NamedTable([])
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => base_schema = decode_named_struct(sub.read_submsg())
            (3, 2) => filter = Some(decode_expr_reader(sub.read_submsg()))
            (5, 2) => {
              let vsub = sub.read_submsg()
              let rows : Array[Array[Expression]] = []
              while vsub.has_more() {
                let (vf, vwt) = vsub.read_tag()
                if vf == 2 && vwt == 2 {
                  let rsub = vsub.read_submsg()
                  let row : Array[Expression] = []
                  while rsub.has_more() {
                    let (rf, rwt) = rsub.read_tag()
                    if rf == 1 && rwt == 2 {
                      row.push(decode_expr_reader(rsub.read_submsg()))
                    } else {
                      rsub.skip_field(rwt)
                    }
                  }
                  rows.push(row)
                } else {
                  vsub.skip_field(vwt)
                }
              }
              read_type = VirtualTable(rows)
            }
            (6, 2) => {
              let lsub = sub.read_submsg()
              let items : Array[FileItem] = []
              while lsub.has_more() {
                let (lf, lwt) = lsub.read_tag()
                if lf == 1 && lwt == 2 {
                  let isub = lsub.read_submsg()
                  let mut uri_file = ""
                  let mut partition_index = 0UL
                  let mut start = 0UL
                  let mut length = 0UL
                  let mut format : LocalFileFormat = Parquet
                  while isub.has_more() {
                    let (itf, itwt) = isub.read_tag()
                    match (itf, itwt) {
                      (1, 2) | (2, 2) | (3, 2) | (4, 2) =>
                        uri_file = isub.read_string()
                      (6, 0) => partition_index = isub.read_varint()
                      (7, 0) => start = isub.read_varint()
                      (8, 0) => length = isub.read_varint()
                      (9, 2) => {
                        let _ = isub.read_submsg()
                        format = Parquet
                      }
                      (10, 2) => {
                        let _ = isub.read_submsg()
                        format = Arrow
                      }
                      (11, 2) => {
                        let _ = isub.read_submsg()
                        format = Orc
                      }
                      (14, 2) => {
                        let tsub = isub.read_submsg()
                        let mut delim = ","
                        while tsub.has_more() {
                          let (tf, twt) = tsub.read_tag()
                          if tf == 1 && twt == 2 {
                            delim = tsub.read_string()
                          } else {
                            tsub.skip_field(twt)
                          }
                        }
                        format = Text(delim)
                      }
                      _ => isub.skip_field(itwt)
                    }
                  }
                  items.push({
                    uri_file,
                    partition_index,
                    start,
                    length,
                    format,
                  })
                } else {
                  lsub.skip_field(lwt)
                }
              }
              read_type = LocalFiles(items)
            }
            (7, 2) => {
              let nsub = sub.read_submsg()
              let names : Array[String] = []
              while nsub.has_more() {
                let (nf, nwt) = nsub.read_tag()
                if nf == 1 && nwt == 2 {
                  names.push(nsub.read_string())
                } else {
                  nsub.skip_field(nwt)
                }
              }
              read_type = NamedTable(names)
            }
            _ => sub.skip_field(swt)
          }
        }
        result = Some(Read({ common, base_schema, filter, read_type, }))
      }
      2 => {
        let mut common = RelCommon::direct()
        let mut inp : Rel? = None
        let mut cond : Expression? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inp = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => cond = Some(decode_expr_reader(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        match (inp, cond) {
          (Some(i), Some(c)) =>
            result = Some(Filter({ common, input: i, condition: c, }))
          _ => raise MissingField("FilterRel.input/condition")
        }
      }
      3 => {
        let mut common = RelCommon::direct()
        let mut inp : Rel? = None
        let mut offset_expr : Expression? = None
        let mut count_expr : Expression? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inp = Some(decode_rel_reader(sub.read_submsg()))
            // Backwards compatibility with Substrait v0.44-0.60 scalar offset/count
            (3, 0) =>
              offset_expr = Some(
                Literal(
                  Literal::new(I64(sub.read_varint().reinterpret_as_int64())),
                ),
              )
            (4, 0) => {
              let c = sub.read_varint().reinterpret_as_int64()
              if c >= 0L {
                count_expr = Some(Literal(Literal::new(I64(c))))
              }
            }
            (5, 2) => offset_expr = Some(decode_expr_reader(sub.read_submsg()))
            (6, 2) => count_expr = Some(decode_expr_reader(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        match inp {
          Some(i) =>
            result = Some(Fetch({ common, input: i, offset_expr, count_expr, }))
          None => raise MissingField("FetchRel.input")
        }
      }
      4 => {
        let mut common = RelCommon::direct()
        let mut inp : Rel? = None
        let groupings : Array[Grouping] = []
        let measures : Array[Measure] = []
        let grouping_expressions : Array[Expression] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inp = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => {
              let gsub = sub.read_submsg()
              let refs : Array[UInt32] = []
              while gsub.has_more() {
                let (gf, gwt) = gsub.read_tag()
                if gf == 2 && gwt == 0 {
                  refs.push(gsub.read_varint().to_uint())
                } else if gf == 2 && gwt == 2 {
                  let p = gsub.read_submsg()
                  while p.has_more() {
                    refs.push(p.read_varint().to_uint())
                  }
                } else if gf == 1 && gwt == 2 {
                  // Legacy Substrait Grouping.grouping_expressions (field 1)
                  let expr = decode_expr_reader(gsub.read_submsg())
                  let idx = grouping_expressions.length().reinterpret_as_uint()
                  grouping_expressions.push(expr)
                  refs.push(idx)
                } else {
                  gsub.skip_field(gwt)
                }
              }
              groupings.push({ expression_references: refs, })
            }
            (4, 2) => {
              let msub = sub.read_submsg()
              let mut af : AggregateFunction? = None
              let mut mf : Expression? = None
              while msub.has_more() {
                let (mfld, mwt) = msub.read_tag()
                if mfld == 1 && mwt == 2 {
                  af = Some(decode_agg_func(msub.read_submsg()))
                } else if mfld == 2 && mwt == 2 {
                  mf = Some(decode_expr_reader(msub.read_submsg()))
                } else {
                  msub.skip_field(mwt)
                }
              }
              match af {
                Some(a) => measures.push({ measure: a, filter: mf, })
                None => raise MissingField("Measure.measure")
              }
            }
            (5, 2) =>
              grouping_expressions.push(decode_expr_reader(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        match inp {
          Some(i) =>
            result = Some(
              Aggregate({
                common,
                input: i,
                groupings,
                measures,
                grouping_expressions,
              }),
            )
          None => raise MissingField("AggregateRel.input")
        }
      }
      5 => {
        let mut common = RelCommon::direct()
        let mut inp : Rel? = None
        let sorts : Array[SortField] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inp = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => sorts.push(decode_sort_field(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        match inp {
          Some(i) => result = Some(Sort({ common, input: i, sorts, }))
          None => raise MissingField("SortRel.input")
        }
      }
      6 => {
        let mut common = RelCommon::direct()
        let mut left : Rel? = None
        let mut right : Rel? = None
        let mut expr : Expression? = None
        let mut post : Expression? = None
        let mut jt : JoinType = Inner
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => left = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => right = Some(decode_rel_reader(sub.read_submsg()))
            (4, 2) => expr = Some(decode_expr_reader(sub.read_submsg()))
            (5, 2) => post = Some(decode_expr_reader(sub.read_submsg()))
            (6, 0) => jt = JoinType::from_proto_int(sub.read_varint().to_int())
            _ => sub.skip_field(swt)
          }
        }
        match (left, right) {
          (Some(l), Some(ri)) =>
            result = Some(
              Join({
                common,
                left: l,
                right: ri,
                expression: expr,
                post_join_filter: post,
                join_type: jt,
              }),
            )
          _ => raise MissingField("JoinRel.left/right")
        }
      }
      7 => {
        let mut common = RelCommon::direct()
        let mut inp : Rel? = None
        let exprs : Array[Expression] = []
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inp = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => exprs.push(decode_expr_reader(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        match inp {
          Some(i) =>
            result = Some(Project({ common, input: i, expressions: exprs, }))
          None => raise MissingField("ProjectRel.input")
        }
      }
      8 => {
        let mut common = RelCommon::direct()
        let inputs : Array[Rel] = []
        let mut op : SetOp = UnionAll
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inputs.push(decode_rel_reader(sub.read_submsg()))
            (3, 0) => op = SetOp::from_proto_int(sub.read_varint().to_int())
            _ => sub.skip_field(swt)
          }
        }
        result = Some(Set({ common, inputs, op, }))
      }
      12 => {
        let mut common = RelCommon::direct()
        let mut left : Rel? = None
        let mut right : Rel? = None
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => left = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => right = Some(decode_rel_reader(sub.read_submsg()))
            _ => sub.skip_field(swt)
          }
        }
        match (left, right) {
          (Some(l), Some(ri)) =>
            result = Some(Cross({ common, left: l, right: ri, }))
          _ => raise MissingField("CrossRel.left/right")
        }
      }
      23 => {
        let mut common = RelCommon::direct()
        let mut inp : Rel? = None
        let sorts : Array[SortField] = []
        let mut offset : Expression? = None
        let mut count : Expression? = None
        let mut mode : FetchMode = RowsOnly
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 2) => common = decode_rel_common(sub.read_submsg())
            (2, 2) => inp = Some(decode_rel_reader(sub.read_submsg()))
            (3, 2) => sorts.push(decode_sort_field(sub.read_submsg()))
            (4, 2) => offset = Some(decode_expr_reader(sub.read_submsg()))
            (5, 2) => count = Some(decode_expr_reader(sub.read_submsg()))
            (6, 0) =>
              mode = FetchMode::from_proto_int(sub.read_varint().to_int())
            _ => sub.skip_field(swt)
          }
        }
        match inp {
          Some(i) =>
            result = Some(
              TopN({ common, input: i, sorts, offset, count, mode, }),
            )
          None => raise MissingField("TopNRel.input")
        }
      }
      _ => ()
    }
  }
  match result {
    Some(rel) => rel
    None => raise MissingField("Rel.rel_type")
  }
}

///|
pub fn decode_rel(bytes : Bytes) -> Rel raise ProtoError {
  decode_rel_reader(ProtoReader::new(bytes))
}

///|
pub fn encode_plan(plan : Plan) -> Bytes {
  let w = ProtoWriter::new()
  // Field 6: Version
  let vw = ProtoWriter::new()
  vw.write_u32_field(1, plan.version.major_number)
  vw.write_u32_field(2, plan.version.minor_number)
  vw.write_u32_field(3, plan.version.patch_number)
  vw.write_string_field(4, plan.version.git_hash)
  vw.write_string_field(5, plan.version.producer)
  w.write_submsg(6, vw.to_bytes())
  // Field 8: SimpleExtensionURN
  for u in plan.extension_urns {
    let uw = ProtoWriter::new()
    uw.write_u32_field(1, u.extension_urn_anchor)
    uw.write_string_field(2, u.urn)
    w.write_submsg(8, uw.to_bytes())
  }
  // Field 2: SimpleExtensionDeclaration
  for ext in plan.extensions {
    let ew = ProtoWriter::new()
    match ext {
      ExtensionType(urn_ref, anchor, name) => {
        let bw = ProtoWriter::new()
        bw.write_u32_field(2, anchor)
        bw.write_string_field(3, name)
        bw.write_u32_field(4, urn_ref)
        ew.write_submsg(1, bw.to_bytes())
      }
      ExtensionTypeVariation(urn_ref, anchor, name) => {
        let bw = ProtoWriter::new()
        bw.write_u32_field(2, anchor)
        bw.write_string_field(3, name)
        bw.write_u32_field(4, urn_ref)
        ew.write_submsg(2, bw.to_bytes())
      }
      ExtensionFunction(urn_ref, anchor, name) => {
        let bw = ProtoWriter::new()
        bw.write_u32_field(2, anchor)
        bw.write_string_field(3, name)
        bw.write_u32_field(4, urn_ref)
        ew.write_submsg(3, bw.to_bytes())
      }
    }
    w.write_submsg(2, ew.to_bytes())
  }
  // Field 3: PlanRel
  for pr in plan.relations {
    let pw = ProtoWriter::new()
    match pr {
      Rel(r) => pw.write_submsg(1, encode_rel(r))
      Root(rr) => {
        let rw = ProtoWriter::new()
        rw.write_submsg(1, encode_rel(rr.input))
        for n in rr.names {
          rw.write_string_field(2, n, force=true)
        }
        pw.write_submsg(2, rw.to_bytes())
      }
    }
    w.write_submsg(3, pw.to_bytes())
  }
  // Field 5: expected_type_urls
  for url in plan.expected_type_urls {
    w.write_string_field(5, url)
  }
  w.to_bytes()
}

///|
pub fn decode_plan(bytes : Bytes) -> Plan raise ProtoError {
  let r = ProtoReader::new(bytes)
  let mut version = Version::default(producer="")
  let extension_urns : Array[SimpleExtensionURN] = []
  let extensions : Array[SimpleExtensionDecl] = []
  let relations : Array[PlanRel] = []
  let expected_type_urls : Array[String] = []
  while r.has_more() {
    let (f, wt) = r.read_tag()
    match (f, wt) {
      // Support both modern extension_urns (field 8) and legacy extension_uris (field 1)
      (1, 2) | (8, 2) => {
        let sub = r.read_submsg()
        let mut anchor = 0U
        let mut urn = ""
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 0 {
            anchor = sub.read_varint().to_uint()
          } else if sf == 2 && swt == 2 {
            urn = sub.read_string()
          } else {
            sub.skip_field(swt)
          }
        }
        extension_urns.push({ extension_urn_anchor: anchor, urn, })
      }
      (2, 2) => {
        let sub = r.read_submsg()
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if (sf == 1 || sf == 2 || sf == 3) && swt == 2 {
            let bsub = sub.read_submsg()
            let mut urn_ref = 0U
            let mut anchor = 0U
            let mut name = ""
            while bsub.has_more() {
              let (bf, bwt) = bsub.read_tag()
              // Field 4 is extension_urn_reference; field 1 is legacy extension_uri_reference
              if (bf == 4 || bf == 1) && bwt == 0 {
                urn_ref = bsub.read_varint().to_uint()
              } else if bf == 2 && bwt == 0 {
                anchor = bsub.read_varint().to_uint()
              } else if bf == 3 && bwt == 2 {
                name = bsub.read_string()
              } else {
                bsub.skip_field(bwt)
              }
            }
            if sf == 1 {
              extensions.push(ExtensionType(urn_ref, anchor, name))
            } else if sf == 2 {
              extensions.push(ExtensionTypeVariation(urn_ref, anchor, name))
            } else {
              extensions.push(ExtensionFunction(urn_ref, anchor, name))
            }
          } else {
            sub.skip_field(swt)
          }
        }
      }
      (3, 2) => {
        let sub = r.read_submsg()
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          if sf == 1 && swt == 2 {
            relations.push(Rel(decode_rel_reader(sub.read_submsg())))
          } else if sf == 2 && swt == 2 {
            let rsub = sub.read_submsg()
            let mut inp : Rel? = None
            let names : Array[String] = []
            while rsub.has_more() {
              let (rf, rwt) = rsub.read_tag()
              if rf == 1 && rwt == 2 {
                inp = Some(decode_rel_reader(rsub.read_submsg()))
              } else if rf == 2 && rwt == 2 {
                names.push(rsub.read_string())
              } else {
                rsub.skip_field(rwt)
              }
            }
            match inp {
              Some(i) => relations.push(Root({ input: i, names, }))
              None => raise MissingField("RelRoot.input")
            }
          } else {
            sub.skip_field(swt)
          }
        }
      }
      (5, 2) => expected_type_urls.push(r.read_string())
      (6, 2) => {
        let sub = r.read_submsg()
        let mut major = 0U
        let mut minor = 0U
        let mut patch = 0U
        let mut git_hash = ""
        let mut producer = ""
        while sub.has_more() {
          let (sf, swt) = sub.read_tag()
          match (sf, swt) {
            (1, 0) => major = sub.read_varint().to_uint()
            (2, 0) => minor = sub.read_varint().to_uint()
            (3, 0) => patch = sub.read_varint().to_uint()
            (4, 2) => git_hash = sub.read_string()
            (5, 2) => producer = sub.read_string()
            _ => sub.skip_field(swt)
          }
        }
        version = {
          major_number: major,
          minor_number: minor,
          patch_number: patch,
          git_hash,
          producer,
        }
      }
      _ => r.skip_field(wt)
    }
  }
  { version, extension_urns, extensions, relations, expected_type_urls, }
}

///|
pub fn bytes_to_hex(bytes : Bytes) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder(capacity=bytes.length() * 2)
  for i = 0; i < bytes.length(); i = i + 1 {
    let v = bytes[i].to_int()
    let hi = (v >> 4) & 0xF
    let lo = v & 0xF
    sb.write_char(digits[hi].unsafe_to_char())
    sb.write_char(digits[lo].unsafe_to_char())
  }
  sb.to_string()
}

///|
fn hex_nibble(c : Int32) -> Int32? {
  if c >= 48 && c <= 57 {
    Some(c - 48)
  } else if c >= 97 && c <= 102 {
    Some(c - 87)
  } else if c >= 65 && c <= 70 {
    Some(c - 55)
  } else {
    None
  }
}

///|
pub fn hex_to_bytes(hex : String) -> Bytes raise ProtoError {
  if hex.length() % 2 != 0 {
    raise InvalidHex("odd hex string length")
  }
  let buf = Buffer(size_hint=hex.length() / 2)
  let mut i = 0
  while i < hex.length() {
    let hi = match hex_nibble(hex[i].to_int()) {
      Some(v) => v
      None => raise InvalidHex("invalid hex character")
    }
    let lo = match hex_nibble(hex[i + 1].to_int()) {
      Some(v) => v
      None => raise InvalidHex("invalid hex character")
    }
    buf.write_byte(((hi << 4) | lo).to_byte())
    i += 2
  }
  buf.to_bytes()
}
