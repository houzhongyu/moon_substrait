// Substrait Type System (matching substrait/type.proto).

///|
#derive(Eq, Debug)
pub(all) enum Nullability {
  Unspecified
  Nullable
  Required
}

///|
pub fn Nullability::to_proto_int(self : Nullability) -> Int32 {
  match self {
    Unspecified => 0
    Nullable => 1
    Required => 2
  }
}

///|
pub fn Nullability::from_proto_int(v : Int32) -> Nullability {
  match v {
    1 => Nullable
    2 => Required
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) enum Type {
  Bool(Nullability)
  I8(Nullability)
  I16(Nullability)
  I32(Nullability)
  I64(Nullability)
  Fp32(Nullability)
  Fp64(Nullability)
  Str(Nullability)
  Binary(Nullability)
  Date(Nullability)
  Decimal(Int32, Int32, Nullability) // precision, scale, nullability
  Timestamp(Int32, Nullability) // precision (0/3/6/9), nullability
  TimestampTz(Int32, Nullability) // precision, nullability
  Struct(Array[Type], Nullability)
  List(Type, Nullability)
  Map(Type, Type, Nullability)
  UserDefined(UInt32, Nullability)
}

///|
pub fn Type::nullability(self : Type) -> Nullability {
  match self {
    Bool(n)
    | I8(n)
    | I16(n)
    | I32(n)
    | I64(n)
    | Fp32(n)
    | Fp64(n)
    | Str(n)
    | Binary(n)
    | Date(n)
    | Decimal(_, _, n)
    | Timestamp(_, n)
    | TimestampTz(_, n)
    | Struct(_, n)
    | List(_, n)
    | Map(_, _, n)
    | UserDefined(_, n) => n
  }
}

///|
pub fn Type::with_nullability(self : Type, n : Nullability) -> Type {
  match self {
    Bool(_) => Bool(n)
    I8(_) => I8(n)
    I16(_) => I16(n)
    I32(_) => I32(n)
    I64(_) => I64(n)
    Fp32(_) => Fp32(n)
    Fp64(_) => Fp64(n)
    Str(_) => Str(n)
    Binary(_) => Binary(n)
    Date(_) => Date(n)
    Decimal(p, s, _) => Decimal(p, s, n)
    Timestamp(p, _) => Timestamp(p, n)
    TimestampTz(p, _) => TimestampTz(p, n)
    Struct(fs, _) => Struct(fs, n)
    List(el, _) => List(el, n)
    Map(k, v, _) => Map(k, v, n)
    UserDefined(r, _) => UserDefined(r, n)
  }
}

///|
/// Structural type equality ignoring nullability (used for set/join compatibility).
pub fn Type::same_base_kind(self : Type, other : Type) -> Bool {
  match (self, other) {
    (Bool(_), Bool(_))
    | (I8(_), I8(_))
    | (I16(_), I16(_))
    | (I32(_), I32(_))
    | (I64(_), I64(_))
    | (Fp32(_), Fp32(_))
    | (Fp64(_), Fp64(_))
    | (Str(_), Str(_))
    | (Binary(_), Binary(_))
    | (Date(_), Date(_)) => true
    (Decimal(p1, s1, _), Decimal(p2, s2, _)) => p1 == p2 && s1 == s2
    (Timestamp(p1, _), Timestamp(p2, _)) => p1 == p2
    (TimestampTz(p1, _), TimestampTz(p2, _)) => p1 == p2
    (UserDefined(r1, _), UserDefined(r2, _)) => r1 == r2
    (List(a, _), List(b, _)) => a.same_base_kind(b)
    (Map(k1, v1, _), Map(k2, v2, _)) =>
      k1.same_base_kind(k2) && v1.same_base_kind(v2)
    (Struct(fs1, _), Struct(fs2, _)) => {
      if fs1.length() != fs2.length() {
        return false
      }
      for i = 0; i < fs1.length(); i = i + 1 {
        if !fs1[i].same_base_kind(fs2[i]) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
pub fn Type::is_numeric(self : Type) -> Bool {
  match self {
    I8(_) | I16(_) | I32(_) | I64(_) | Fp32(_) | Fp64(_) | Decimal(_, _, _) =>
      true
    _ => false
  }
}

///|
pub fn Type::is_bool(self : Type) -> Bool {
  match self {
    Bool(_) => true
    _ => false
  }
}

///|
/// Short Substrait signature representation (e.g. `i64!`, `string?`, `decimal<10,2>!`).
pub fn Type::short_name(self : Type) -> String {
  let suffix = match self.nullability() {
    Required => "!"
    Nullable => "?"
    Unspecified => ""
  }
  match self {
    Bool(_) => "bool" + suffix
    I8(_) => "i8" + suffix
    I16(_) => "i16" + suffix
    I32(_) => "i32" + suffix
    I64(_) => "i64" + suffix
    Fp32(_) => "fp32" + suffix
    Fp64(_) => "fp64" + suffix
    Str(_) => "string" + suffix
    Binary(_) => "binary" + suffix
    Date(_) => "date" + suffix
    Decimal(p, s, _) => "decimal<\{p},\{s}>" + suffix
    Timestamp(p, _) => "timestamp<\{p}>" + suffix
    TimestampTz(p, _) => "timestamp_tz<\{p}>" + suffix
    Struct(fs, _) => {
      let parts = fs.map(fn(t) { t.short_name() })
      let inner = parts.join(", ")
      "struct<\{inner}>" + suffix
    }
    List(el, _) => "list<\{el.short_name()}>" + suffix
    Map(k, v, _) => "map<\{k.short_name()}, \{v.short_name()}>" + suffix
    UserDefined(r, _) => "udt#\{r}" + suffix
  }
}

///|
/// Count how many DFS names are required by a Substrait NamedStruct for this type.
pub fn Type::dfs_name_count(self : Type) -> Int32 {
  match self {
    Struct(fs, _) => {
      let mut total = 0
      for f in fs {
        total = total + 1 + f.dfs_name_count()
      }
      total
    }
    _ => 0
  }
}

///|
/// NamedStruct models a relation schema (names in depth-first order + struct field types).
#derive(Eq, Debug)
pub(all) struct NamedStruct {
  names : Array[String]
  types : Array[Type]
  nullability : Nullability
}

///|
pub fn NamedStruct::new(
  names : Array[String],
  types : Array[Type],
  nullability~ : Nullability = Required,
) -> NamedStruct {
  { names, types, nullability, }
}

///|
pub fn NamedStruct::expected_name_count(self : NamedStruct) -> Int32 {
  let mut total = 0
  for t in self.types {
    total = total + 1 + t.dfs_name_count()
  }
  total
}

///|
pub fn t_bool(nullability~ : Nullability = Required) -> Type {
  Bool(nullability)
}

///|
pub fn t_i32(nullability~ : Nullability = Required) -> Type {
  I32(nullability)
}

///|
pub fn t_i64(nullability~ : Nullability = Required) -> Type {
  I64(nullability)
}

///|
pub fn t_fp32(nullability~ : Nullability = Required) -> Type {
  Fp32(nullability)
}

///|
pub fn t_fp64(nullability~ : Nullability = Required) -> Type {
  Fp64(nullability)
}

///|
pub fn t_string(nullability~ : Nullability = Required) -> Type {
  Str(nullability)
}

///|
pub fn t_binary(nullability~ : Nullability = Required) -> Type {
  Binary(nullability)
}

///|
pub fn t_date(nullability~ : Nullability = Required) -> Type {
  Date(nullability)
}
