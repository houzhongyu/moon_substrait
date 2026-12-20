// Substrait Expression AST (matching substrait/algebra.proto).

///|
#derive(Eq, Debug)
pub(all) enum LiteralValue {
  Bool(Bool)
  I8(Int32)
  I16(Int32)
  I32(Int32)
  I64(Int64)
  Fp32(Float)
  Fp64(Double)
  Str(String)
  Binary(Bytes)
  Date(Int32) // days since UNIX epoch
  Timestamp(Int32, Int64) // precision, value
  TimestampTz(Int32, Int64) // precision, value
  Null(Type) // typed null literal
  Struct(Array[Literal])
  List(Array[Literal])
  EmptyList(Type) // element type
}

///|
#derive(Eq, Debug)
pub(all) struct Literal {
  value : LiteralValue
  nullable : Bool
}

///|
pub fn Literal::new(value : LiteralValue, nullable~ : Bool = false) -> Literal {
  let is_null = match value {
    Null(_) => true
    _ => nullable
  }
  { value, nullable: is_null, }
}

///|
pub fn Literal::inferred_type(self : Literal) -> Type {
  let n : Nullability = if self.nullable { Nullable } else { Required }
  match self.value {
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
    Timestamp(p, _) => Timestamp(p, n)
    TimestampTz(p, _) => TimestampTz(p, n)
    Null(t) => t.with_nullability(Nullable)
    Struct(fs) => Struct(fs.map(fn(f) { f.inferred_type() }), n)
    List(vs) =>
      if vs.length() > 0 {
        List(vs[0].inferred_type(), n)
      } else {
        List(I64(Nullable), n)
      }
    EmptyList(el) => List(el, n)
  }
}

///|
#derive(Eq, Debug)
pub(all) enum ReferenceSegment {
  StructField(Int32, ReferenceSegment?)
  ListElement(Int32, ReferenceSegment?)
  MapKey(Literal, ReferenceSegment?)
}

///|
#derive(Eq, Debug)
pub(all) enum ReferenceRoot {
  RootReference
  OuterReference(UInt32) // steps_out
  ExprRoot(Expression)
}

///|
#derive(Eq, Debug)
pub(all) struct FieldReference {
  segment : ReferenceSegment
  root : ReferenceRoot
}

///|
pub fn FieldReference::root_field(index : Int32) -> FieldReference {
  { segment: StructField(index, None), root: RootReference, }
}

///|
#derive(Eq, Debug)
pub(all) enum FunctionArgument {
  Value(Expression)
  TypeArg(Type)
  EnumArg(String)
}

///|
#derive(Eq, Debug)
pub(all) struct FunctionOption {
  name : String
  preference : Array[String]
}

///|
#derive(Eq, Debug)
pub(all) struct ScalarFunction {
  function_reference : UInt32
  arguments : Array[FunctionArgument]
  options : Array[FunctionOption]
  output_type : Type
}

///|
#derive(Eq, Debug)
pub(all) struct IfClause {
  if_expr : Expression
  then_expr : Expression
}

///|
#derive(Eq, Debug)
pub(all) struct IfThen {
  ifs : Array[IfClause]
  else_expr : Expression
}

///|
#derive(Eq, Debug)
pub(all) enum FailureBehavior {
  Unspecified
  ReturnNull
  ThrowException
}

///|
pub fn FailureBehavior::to_proto_int(self : FailureBehavior) -> Int32 {
  match self {
    Unspecified => 0
    ReturnNull => 1
    ThrowException => 2
  }
}

///|
pub fn FailureBehavior::from_proto_int(v : Int32) -> FailureBehavior {
  match v {
    1 => ReturnNull
    2 => ThrowException
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) struct Cast {
  target_type : Type
  input : Expression
  failure_behavior : FailureBehavior
}

///|
#derive(Eq, Debug)
pub(all) struct SingularOrList {
  value : Expression
  options : Array[Expression]
}

///|
#derive(Eq, Debug)
pub(all) enum SortDirection {
  Unspecified
  AscNullsFirst
  AscNullsLast
  DescNullsFirst
  DescNullsLast
  Clustered
}

///|
pub fn SortDirection::to_proto_int(self : SortDirection) -> Int32 {
  match self {
    Unspecified => 0
    AscNullsFirst => 1
    AscNullsLast => 2
    DescNullsFirst => 3
    DescNullsLast => 4
    Clustered => 5
  }
}

///|
pub fn SortDirection::from_proto_int(v : Int32) -> SortDirection {
  match v {
    1 => AscNullsFirst
    2 => AscNullsLast
    3 => DescNullsFirst
    4 => DescNullsLast
    5 => Clustered
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) struct SortField {
  expr : Expression
  direction : SortDirection
}

///|
#derive(Eq, Debug)
pub(all) enum AggregationPhase {
  Unspecified
  InitialToIntermediate
  IntermediateToIntermediate
  InitialToResult
  IntermediateToResult
}

///|
pub fn AggregationPhase::to_proto_int(self : AggregationPhase) -> Int32 {
  match self {
    Unspecified => 0
    InitialToIntermediate => 1
    IntermediateToIntermediate => 2
    InitialToResult => 3
    IntermediateToResult => 4
  }
}

///|
pub fn AggregationPhase::from_proto_int(v : Int32) -> AggregationPhase {
  match v {
    1 => InitialToIntermediate
    2 => IntermediateToIntermediate
    3 => InitialToResult
    4 => IntermediateToResult
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) enum AggregationInvocation {
  Unspecified
  All
  Distinct
}

///|
pub fn AggregationInvocation::to_proto_int(
  self : AggregationInvocation,
) -> Int32 {
  match self {
    Unspecified => 0
    All => 1
    Distinct => 2
  }
}

///|
pub fn AggregationInvocation::from_proto_int(
  v : Int32,
) -> AggregationInvocation {
  match v {
    1 => All
    2 => Distinct
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) struct AggregateFunction {
  function_reference : UInt32
  arguments : Array[FunctionArgument]
  options : Array[FunctionOption]
  sorts : Array[SortField]
  phase : AggregationPhase
  invocation : AggregationInvocation
  output_type : Type
}

///|
#derive(Eq, Debug)
pub(all) enum Expression {
  Literal(Literal)
  Selection(FieldReference)
  ScalarFunction(ScalarFunction)
  IfThen(IfThen)
  Cast(Cast)
  SingularOrList(SingularOrList)
}
