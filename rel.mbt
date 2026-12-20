// Substrait Relations and Plan AST (matching substrait/algebra.proto, plan.proto, extensions.proto).

///|
#derive(Eq, Debug)
pub(all) enum EmitKind {
  Direct
  Emit(Array[Int32])
}

///|
#derive(Eq, Debug)
pub(all) struct RelHint {
  alias_name : String
  output_names : Array[String]
  row_count : Double?
}

///|
#derive(Eq, Debug)
pub(all) struct RelCommon {
  emit_kind : EmitKind
  hint : RelHint?
}

///|
pub fn RelCommon::direct() -> RelCommon {
  { emit_kind: Direct, hint: None, }
}

///|
pub fn RelCommon::emit(mapping : Array[Int32]) -> RelCommon {
  { emit_kind: Emit(mapping), hint: None, }
}

///|
#derive(Eq, Debug)
pub(all) enum LocalFileFormat {
  Parquet
  Arrow
  Orc
  Text(String) // delimiter
}

///|
#derive(Eq, Debug)
pub(all) struct FileItem {
  uri_file : String
  partition_index : UInt64
  start : UInt64
  length : UInt64
  format : LocalFileFormat
}

///|
#derive(Eq, Debug)
pub(all) enum ReadType {
  NamedTable(Array[String])
  VirtualTable(Array[Array[Expression]]) // rows of expressions
  LocalFiles(Array[FileItem])
}

///|
#derive(Eq, Debug)
pub(all) struct ReadRel {
  common : RelCommon
  base_schema : NamedStruct
  filter : Expression?
  read_type : ReadType
}

///|
#derive(Eq, Debug)
pub(all) struct FilterRel {
  common : RelCommon
  input : Rel
  condition : Expression
}

///|
#derive(Eq, Debug)
pub(all) struct ProjectRel {
  common : RelCommon
  input : Rel
  expressions : Array[Expression]
}

///|
#derive(Eq, Debug)
pub(all) enum JoinType {
  Unspecified
  Inner
  Outer
  Left
  Right
  LeftSemi
  LeftAnti
  LeftSingle
  RightSemi
  RightAnti
  RightSingle
}

///|
pub fn JoinType::to_proto_int(self : JoinType) -> Int32 {
  match self {
    Unspecified => 0
    Inner => 1
    Outer => 2
    Left => 3
    Right => 4
    LeftSemi => 5
    LeftAnti => 6
    LeftSingle => 7
    RightSemi => 8
    RightAnti => 9
    RightSingle => 10
  }
}

///|
pub fn JoinType::from_proto_int(v : Int32) -> JoinType {
  match v {
    1 => Inner
    2 => Outer
    3 => Left
    4 => Right
    5 => LeftSemi
    6 => LeftAnti
    7 => LeftSingle
    8 => RightSemi
    9 => RightAnti
    10 => RightSingle
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) struct JoinRel {
  common : RelCommon
  left : Rel
  right : Rel
  expression : Expression?
  post_join_filter : Expression?
  join_type : JoinType
}

///|
#derive(Eq, Debug)
pub(all) struct CrossRel {
  common : RelCommon
  left : Rel
  right : Rel
}

///|
#derive(Eq, Debug)
pub(all) struct FetchRel {
  common : RelCommon
  input : Rel
  offset_expr : Expression?
  count_expr : Expression?
}

///|
#derive(Eq, Debug)
pub(all) struct Grouping {
  expression_references : Array[UInt32]
}

///|
#derive(Eq, Debug)
pub(all) struct Measure {
  measure : AggregateFunction
  filter : Expression?
}

///|
#derive(Eq, Debug)
pub(all) struct AggregateRel {
  common : RelCommon
  input : Rel
  groupings : Array[Grouping]
  measures : Array[Measure]
  grouping_expressions : Array[Expression]
}

///|
#derive(Eq, Debug)
pub(all) struct SortRel {
  common : RelCommon
  input : Rel
  sorts : Array[SortField]
}

///|
#derive(Eq, Debug)
pub(all) enum SetOp {
  Unspecified
  MinusPrimary
  MinusMultiset
  IntersectionPrimary
  IntersectionMultiset
  UnionDistinct
  UnionAll
  MinusPrimaryAll
  IntersectionMultisetAll
}

///|
pub fn SetOp::to_proto_int(self : SetOp) -> Int32 {
  match self {
    Unspecified => 0
    MinusPrimary => 1
    MinusMultiset => 2
    IntersectionPrimary => 3
    IntersectionMultiset => 4
    UnionDistinct => 5
    UnionAll => 6
    MinusPrimaryAll => 7
    IntersectionMultisetAll => 8
  }
}

///|
pub fn SetOp::from_proto_int(v : Int32) -> SetOp {
  match v {
    1 => MinusPrimary
    2 => MinusMultiset
    3 => IntersectionPrimary
    4 => IntersectionMultiset
    5 => UnionDistinct
    6 => UnionAll
    7 => MinusPrimaryAll
    8 => IntersectionMultisetAll
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) struct SetRel {
  common : RelCommon
  inputs : Array[Rel]
  op : SetOp
}

///|
#derive(Eq, Debug)
pub(all) enum FetchMode {
  Unspecified
  RowsOnly
  WithTies
}

///|
pub fn FetchMode::to_proto_int(self : FetchMode) -> Int32 {
  match self {
    Unspecified => 0
    RowsOnly => 1
    WithTies => 2
  }
}

///|
pub fn FetchMode::from_proto_int(v : Int32) -> FetchMode {
  match v {
    1 => RowsOnly
    2 => WithTies
    _ => Unspecified
  }
}

///|
#derive(Eq, Debug)
pub(all) struct TopNRel {
  common : RelCommon
  input : Rel
  sorts : Array[SortField]
  offset : Expression?
  count : Expression?
  mode : FetchMode
}

///|
#derive(Eq, Debug)
pub(all) enum Rel {
  Read(ReadRel)
  Filter(FilterRel)
  Project(ProjectRel)
  Join(JoinRel)
  Cross(CrossRel)
  Fetch(FetchRel)
  Aggregate(AggregateRel)
  Sort(SortRel)
  Set(SetRel)
  TopN(TopNRel)
}

///|
pub fn Rel::common(self : Rel) -> RelCommon {
  match self {
    Read(r) => r.common
    Filter(r) => r.common
    Project(r) => r.common
    Join(r) => r.common
    Cross(r) => r.common
    Fetch(r) => r.common
    Aggregate(r) => r.common
    Sort(r) => r.common
    Set(r) => r.common
    TopN(r) => r.common
  }
}

///|
pub fn Rel::with_common(self : Rel, common : RelCommon) -> Rel {
  match self {
    Read(r) => Read({ ..r, common, })
    Filter(r) => Filter({ ..r, common, })
    Project(r) => Project({ ..r, common, })
    Join(r) => Join({ ..r, common, })
    Cross(r) => Cross({ ..r, common, })
    Fetch(r) => Fetch({ ..r, common, })
    Aggregate(r) => Aggregate({ ..r, common, })
    Sort(r) => Sort({ ..r, common, })
    Set(r) => Set({ ..r, common, })
    TopN(r) => TopN({ ..r, common, })
  }
}

///|
#derive(Eq, Debug)
pub(all) struct RelRoot {
  input : Rel
  names : Array[String]
}

///|
#derive(Eq, Debug)
pub(all) enum PlanRel {
  Rel(Rel)
  Root(RelRoot)
}

///|
#derive(Eq, Debug)
pub(all) struct Version {
  major_number : UInt32
  minor_number : UInt32
  patch_number : UInt32
  git_hash : String
  producer : String
}

///|
pub fn Version::default(producer~ : String = "moon_substrait") -> Version {
  {
    major_number: 0U,
    minor_number: 65U,
    patch_number: 0U,
    git_hash: "",
    producer,
  }
}

///|
#derive(Eq, Debug)
pub(all) struct SimpleExtensionURN {
  extension_urn_anchor : UInt32
  urn : String
}

///|
#derive(Eq, Debug)
pub(all) enum SimpleExtensionDecl {
  ExtensionType(UInt32, UInt32, String) // urn_ref, type_anchor, name
  ExtensionTypeVariation(UInt32, UInt32, String) // urn_ref, variation_anchor, name
  ExtensionFunction(UInt32, UInt32, String) // urn_ref, function_anchor, name
}

///|
#derive(Eq, Debug)
pub(all) struct Plan {
  version : Version
  extension_urns : Array[SimpleExtensionURN]
  extensions : Array[SimpleExtensionDecl]
  relations : Array[PlanRel]
  expected_type_urls : Array[String]
}

///|
pub fn Plan::new(
  relations : Array[PlanRel],
  extension_urns~ : Array[SimpleExtensionURN] = [],
  extensions~ : Array[SimpleExtensionDecl] = [],
  version~ : Version = Version::default(),
  expected_type_urls~ : Array[String] = [],
) -> Plan {
  { version, extension_urns, extensions, relations, expected_type_urls, }
}

///|
/// Resolve a function anchor to its base function name (stripping Substrait `:sig` suffix).
pub fn Plan::function_name(self : Plan, anchor : UInt32) -> String? {
  for ext in self.extensions {
    match ext {
      ExtensionFunction(_, a, name) if a == anchor => return Some(name)
      _ => ()
    }
  }
  None
}

///|
/// Extract base name before `:` from a Substrait compound function signature (e.g. `add:i64_i64` -> `add`).
pub fn base_function_name(compound : String) -> String {
  match compound.find(":") {
    Some(idx) => compound[:idx].to_owned()
    None => compound
  }
}
