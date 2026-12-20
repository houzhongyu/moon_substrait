// Ergonomic Fluent PlanBuilder with automatic Substrait extension URN & anchor management.

///|
pub const URN_ARITHMETIC : String = "extension:io.substrait:functions_arithmetic"

///|
pub const URN_COMPARISON : String = "extension:io.substrait:functions_comparison"

///|
pub const URN_BOOLEAN : String = "extension:io.substrait:functions_boolean"

///|
pub const URN_AGGREGATE : String = "extension:io.substrait:functions_aggregate_generic"

///|
pub const URN_STRING : String = "extension:io.substrait:functions_string"

///|
pub struct PlanBuilder {
  version : Version
  urns : Array[SimpleExtensionURN]
  urn_map : Map[String, UInt32]
  extensions : Array[SimpleExtensionDecl]
  func_map : Map[String, UInt32]
  mut next_urn : UInt32
  mut next_anchor : UInt32
}

///|
pub fn PlanBuilder::new(producer~ : String = "moon_substrait") -> PlanBuilder {
  {
    version: Version::default(producer~),
    urns: [],
    urn_map: {},
    extensions: [],
    func_map: {},
    next_urn: 1U,
    next_anchor: 1U,
  }
}

///|
pub fn PlanBuilder::register_urn(self : PlanBuilder, urn : String) -> UInt32 {
  match self.urn_map.get(urn) {
    Some(id) => id
    None => {
      let id = self.next_urn
      self.next_urn += 1U
      self.urn_map[urn] = id
      self.urns.push({ extension_urn_anchor: id, urn, })
      id
    }
  }
}

///|
pub fn PlanBuilder::register_function(
  self : PlanBuilder,
  urn : String,
  name : String,
) -> UInt32 {
  let key = "\{urn}::\{name}"
  match self.func_map.get(key) {
    Some(id) => id
    None => {
      let urn_ref = self.register_urn(urn)
      let id = self.next_anchor
      self.next_anchor += 1U
      self.func_map[key] = id
      self.extensions.push(ExtensionFunction(urn_ref, id, name))
      id
    }
  }
}

///|
pub fn PlanBuilder::build(
  self : PlanBuilder,
  root : Rel,
  output_names : Array[String],
) -> Plan {
  {
    version: self.version,
    extension_urns: self.urns.copy(),
    extensions: self.extensions.copy(),
    relations: [Root({ input: root, names: output_names, })],
    expected_type_urls: [],
  }
}

///|
pub fn PlanBuilder::build_multi(
  self : PlanBuilder,
  relations : Array[PlanRel],
) -> Plan {
  {
    version: self.version,
    extension_urns: self.urns.copy(),
    extensions: self.extensions.copy(),
    relations,
    expected_type_urls: [],
  }
}

// --- Expression Constructors ---

///|
pub fn col(index : Int32) -> Expression {
  Selection(FieldReference::root_field(index))
}

///|
pub fn lit_bool(v : Bool) -> Expression {
  Literal(Literal::new(Bool(v)))
}

///|
pub fn lit_i32(v : Int32) -> Expression {
  Literal(Literal::new(I32(v)))
}

///|
pub fn lit_i64(v : Int64) -> Expression {
  Literal(Literal::new(I64(v)))
}

///|
pub fn lit_fp64(v : Double) -> Expression {
  Literal(Literal::new(Fp64(v)))
}

///|
pub fn lit_str(s : String) -> Expression {
  Literal(Literal::new(Str(s)))
}

///|
pub fn lit_null(ty : Type) -> Expression {
  Literal(Literal::new(Null(ty), nullable=true))
}

///|
pub fn PlanBuilder::call(
  self : PlanBuilder,
  urn : String,
  name : String,
  args : Array[Expression],
  output_type : Type,
) -> Expression {
  let anchor = self.register_function(urn, name)
  ScalarFunction({
    function_reference: anchor,
    arguments: args.map(fn(e) { Value(e) }),
    options: [],
    output_type,
  })
}

///|
pub fn PlanBuilder::add(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
  output_type~ : Type = t_i64(),
) -> Expression {
  self.call(URN_ARITHMETIC, "add", [a, b], output_type)
}

///|
pub fn PlanBuilder::sub(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
  output_type~ : Type = t_i64(),
) -> Expression {
  self.call(URN_ARITHMETIC, "subtract", [a, b], output_type)
}

///|
pub fn PlanBuilder::mul(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
  output_type~ : Type = t_i64(),
) -> Expression {
  self.call(URN_ARITHMETIC, "multiply", [a, b], output_type)
}

///|
pub fn PlanBuilder::div(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
  output_type~ : Type = t_fp64(nullability=Nullable),
) -> Expression {
  self.call(URN_ARITHMETIC, "divide", [a, b], output_type)
}

///|
pub fn PlanBuilder::eq(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_COMPARISON, "equal", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::neq(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_COMPARISON, "not_equal", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::lt(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_COMPARISON, "lt", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::lte(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_COMPARISON, "lte", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::gt(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_COMPARISON, "gt", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::gte(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_COMPARISON, "gte", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::and_(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_BOOLEAN, "and", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::or_(
  self : PlanBuilder,
  a : Expression,
  b : Expression,
) -> Expression {
  self.call(URN_BOOLEAN, "or", [a, b], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::not_(self : PlanBuilder, a : Expression) -> Expression {
  self.call(URN_BOOLEAN, "not", [a], t_bool(nullability=Nullable))
}

///|
pub fn PlanBuilder::is_null(self : PlanBuilder, a : Expression) -> Expression {
  self.call(URN_COMPARISON, "is_null", [a], t_bool())
}

///|
pub fn PlanBuilder::agg_measure(
  self : PlanBuilder,
  name : String,
  args : Array[Expression],
  output_type : Type,
  filter~ : Expression? = None,
  invocation~ : AggregationInvocation = All,
) -> Measure {
  let anchor = self.register_function(URN_AGGREGATE, name)
  {
    measure: {
      function_reference: anchor,
      arguments: args.map(fn(e) { Value(e) }),
      options: [],
      sorts: [],
      phase: InitialToResult,
      invocation,
      output_type,
    },
    filter,
  }
}

///|
pub fn PlanBuilder::sum(
  self : PlanBuilder,
  expr : Expression,
  output_type~ : Type = t_fp64(nullability=Nullable),
  filter~ : Expression? = None,
) -> Measure {
  self.agg_measure("sum", [expr], output_type, filter~)
}

///|
pub fn PlanBuilder::count(
  self : PlanBuilder,
  expr : Expression,
  filter~ : Expression? = None,
  invocation~ : AggregationInvocation = All,
) -> Measure {
  self.agg_measure("count", [expr], t_i64(), filter~, invocation~)
}

///|
pub fn PlanBuilder::count_star(
  self : PlanBuilder,
  filter~ : Expression? = None,
) -> Measure {
  self.agg_measure("count", [], t_i64(), filter~)
}

///|
pub fn PlanBuilder::avg(
  self : PlanBuilder,
  expr : Expression,
  filter~ : Expression? = None,
) -> Measure {
  self.agg_measure("avg", [expr], t_fp64(nullability=Nullable), filter~)
}

///|
pub fn PlanBuilder::min_(
  self : PlanBuilder,
  expr : Expression,
  output_type : Type,
  filter~ : Expression? = None,
) -> Measure {
  self.agg_measure(
    "min",
    [expr],
    output_type.with_nullability(Nullable),
    filter~,
  )
}

///|
pub fn PlanBuilder::max_(
  self : PlanBuilder,
  expr : Expression,
  output_type : Type,
  filter~ : Expression? = None,
) -> Measure {
  self.agg_measure(
    "max",
    [expr],
    output_type.with_nullability(Nullable),
    filter~,
  )
}

// --- Relation Constructors ---

///|
pub fn rel_scan(
  table_names : Array[String],
  schema : NamedStruct,
  filter~ : Expression? = None,
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Read({
    common,
    base_schema: schema,
    filter,
    read_type: NamedTable(table_names),
  })
}

///|
pub fn rel_virtual(
  schema : NamedStruct,
  rows : Array[Array[Expression]],
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Read({
    common,
    base_schema: schema,
    filter: None,
    read_type: VirtualTable(rows),
  })
}

///|
pub fn rel_filter(
  input : Rel,
  condition : Expression,
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Filter({ common, input, condition, })
}

///|
pub fn rel_project(
  input : Rel,
  expressions : Array[Expression],
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Project({ common, input, expressions, })
}

///|
pub fn rel_join(
  left : Rel,
  right : Rel,
  join_type : JoinType,
  condition~ : Expression? = None,
  post_join_filter~ : Expression? = None,
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Join({
    common,
    left,
    right,
    expression: condition,
    post_join_filter,
    join_type,
  })
}

///|
pub fn rel_cross(
  left : Rel,
  right : Rel,
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Cross({ common, left, right, })
}

///|
pub fn rel_aggregate(
  input : Rel,
  grouping_exprs : Array[Expression],
  measures : Array[Measure],
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  let refs : Array[UInt32] = []
  for i = 0; i < grouping_exprs.length(); i = i + 1 {
    refs.push(i.reinterpret_as_uint())
  }
  let groupings : Array[Grouping] = if grouping_exprs.length() > 0 {
    [{ expression_references: refs, }]
  } else {
    []
  }
  Aggregate({
    common,
    input,
    groupings,
    measures,
    grouping_expressions: grouping_exprs,
  })
}

///|
pub fn rel_sort(
  input : Rel,
  sorts : Array[SortField],
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Sort({ common, input, sorts, })
}

///|
pub fn rel_fetch(
  input : Rel,
  offset~ : Int64? = None,
  count~ : Int64? = None,
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Fetch({
    common,
    input,
    offset_expr: offset.map(fn(v) { lit_i64(v) }),
    count_expr: count.map(fn(v) { lit_i64(v) }),
  })
}

///|
pub fn rel_top_n(
  input : Rel,
  sorts : Array[SortField],
  offset~ : Int64? = None,
  count~ : Int64? = None,
  mode~ : FetchMode = RowsOnly,
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  TopN({
    common,
    input,
    sorts,
    offset: offset.map(fn(v) { lit_i64(v) }),
    count: count.map(fn(v) { lit_i64(v) }),
    mode,
  })
}

///|
pub fn rel_set(
  op : SetOp,
  inputs : Array[Rel],
  common~ : RelCommon = RelCommon::direct(),
) -> Rel {
  Set({ common, inputs, op, })
}
