// Canonical Substrait JSON codec (matching Protobuf3 JSON mapping).

///|
#derive(Eq, Debug)
pub suberror JsonCodecError {
  InvalidJson(String)
  ExpectedObject(String)
  ExpectedArray(String)
  ExpectedString(String)
  ExpectedNumber(String)
  ExpectedBool(String)
  MissingKey(String)
  InvalidValue(String)
}

///|
fn j_obj(pairs : Array[(String, Json)]) -> Json {
  let m : Map[String, Json] = Map([])
  for p in pairs {
    m[p.0] = p.1
  }
  Json::object(m)
}

///|
fn nullability_to_str(n : Nullability) -> String {
  match n {
    Unspecified => "NULLABILITY_UNSPECIFIED"
    Nullable => "NULLABILITY_NULLABLE"
    Required => "NULLABILITY_REQUIRED"
  }
}

///|
fn nullability_from_str(s : String) -> Nullability {
  match s {
    "NULLABILITY_NULLABLE" => Nullable
    "NULLABILITY_REQUIRED" => Required
    _ => Unspecified
  }
}

///|
fn type_to_json(ty : Type) -> Json {
  let n = Json::string(nullability_to_str(ty.nullability()))
  match ty {
    Bool(_) => j_obj([("bool", j_obj([("nullability", n)]))])
    I8(_) => j_obj([("i8", j_obj([("nullability", n)]))])
    I16(_) => j_obj([("i16", j_obj([("nullability", n)]))])
    I32(_) => j_obj([("i32", j_obj([("nullability", n)]))])
    I64(_) => j_obj([("i64", j_obj([("nullability", n)]))])
    Fp32(_) => j_obj([("fp32", j_obj([("nullability", n)]))])
    Fp64(_) => j_obj([("fp64", j_obj([("nullability", n)]))])
    Str(_) => j_obj([("string", j_obj([("nullability", n)]))])
    Binary(_) => j_obj([("binary", j_obj([("nullability", n)]))])
    Date(_) => j_obj([("date", j_obj([("nullability", n)]))])
    Decimal(p, s, _) =>
      j_obj([
        (
          "decimal",
          j_obj([
            ("precision", Json::number(p.to_double())),
            ("scale", Json::number(s.to_double())),
            ("nullability", n),
          ]),
        ),
      ])
    Timestamp(p, _) =>
      j_obj([
        (
          "precisionTimestamp",
          j_obj([("precision", Json::number(p.to_double())), ("nullability", n)]),
        ),
      ])
    TimestampTz(p, _) =>
      j_obj([
        (
          "precisionTimestampTz",
          j_obj([("precision", Json::number(p.to_double())), ("nullability", n)]),
        ),
      ])
    Struct(fs, _) =>
      j_obj([
        (
          "struct",
          j_obj([
            ("types", Json::array(fs.map(type_to_json))),
            ("nullability", n),
          ]),
        ),
      ])
    List(el, _) =>
      j_obj([("list", j_obj([("type", type_to_json(el)), ("nullability", n)]))])
    Map(k, v, _) =>
      j_obj([
        (
          "map",
          j_obj([
            ("key", type_to_json(k)),
            ("value", type_to_json(v)),
            ("nullability", n),
          ]),
        ),
      ])
    UserDefined(r, _) =>
      j_obj([
        (
          "userDefined",
          j_obj([
            ("typeReference", Json::number(r.to_double())),
            ("nullability", n),
          ]),
        ),
      ])
  }
}

///|
fn literal_to_json(lit : Literal) -> Json {
  let pairs : Array[(String, Json)] = []
  match lit.value {
    Bool(v) => pairs.push(("boolean", Json::boolean(v)))
    I8(v) => pairs.push(("i8", Json::number(v.to_double())))
    I16(v) => pairs.push(("i16", Json::number(v.to_double())))
    I32(v) => pairs.push(("i32", Json::number(v.to_double())))
    I64(v) => pairs.push(("i64", Json::string(v.to_string())))
    Fp32(v) => pairs.push(("fp32", Json::number(v.to_double())))
    Fp64(v) => pairs.push(("fp64", Json::number(v)))
    Str(s) => pairs.push(("string", Json::string(s)))
    Binary(b) => pairs.push(("binary", Json::string(bytes_to_hex(b))))
    Date(d) => pairs.push(("date", Json::number(d.to_double())))
    Timestamp(p, v) =>
      pairs.push(
        (
          "precisionTimestamp",
          j_obj([
            ("precision", Json::number(p.to_double())),
            ("value", Json::string(v.to_string())),
          ]),
        ),
      )
    TimestampTz(p, v) =>
      pairs.push(
        (
          "precisionTimestampTz",
          j_obj([
            ("precision", Json::number(p.to_double())),
            ("value", Json::string(v.to_string())),
          ]),
        ),
      )
    Null(ty) => pairs.push(("null", type_to_json(ty)))
    Struct(fs) =>
      pairs.push(
        ("struct", j_obj([("fields", Json::array(fs.map(literal_to_json)))])),
      )
    List(vs) =>
      pairs.push(
        ("list", j_obj([("values", Json::array(vs.map(literal_to_json)))])),
      )
    EmptyList(el) =>
      pairs.push(("emptyList", j_obj([("type", type_to_json(el))])))
  }
  if lit.nullable {
    match lit.value {
      Null(_) | EmptyList(_) => ()
      _ => pairs.push(("nullable", Json::boolean(true)))
    }
  }
  j_obj(pairs)
}

///|
fn segment_to_json(seg : ReferenceSegment) -> Json {
  match seg {
    StructField(i, child) => {
      let ps : Array[(String, Json)] = [("field", Json::number(i.to_double()))]
      match child {
        Some(c) => ps.push(("child", segment_to_json(c)))
        None => ()
      }
      j_obj([("structField", j_obj(ps))])
    }
    ListElement(i, child) => {
      let ps : Array[(String, Json)] = [("offset", Json::number(i.to_double()))]
      match child {
        Some(c) => ps.push(("child", segment_to_json(c)))
        None => ()
      }
      j_obj([("listElement", j_obj(ps))])
    }
    MapKey(k, child) => {
      let ps : Array[(String, Json)] = [("mapKey", literal_to_json(k))]
      match child {
        Some(c) => ps.push(("child", segment_to_json(c)))
        None => ()
      }
      j_obj([("mapKey", j_obj(ps))])
    }
  }
}

///|
fn func_arg_to_json(arg : FunctionArgument) -> Json {
  match arg {
    Value(e) => j_obj([("value", expr_to_json(e))])
    TypeArg(t) => j_obj([("type", type_to_json(t))])
    EnumArg(s) => j_obj([("enum", Json::string(s))])
  }
}

///|
fn expr_to_json(expr : Expression) -> Json {
  match expr {
    Literal(l) => j_obj([("literal", literal_to_json(l))])
    Selection(fr) => {
      let ps : Array[(String, Json)] = [
        ("directReference", segment_to_json(fr.segment)),
      ]
      match fr.root {
        RootReference => ps.push(("rootReference", j_obj([])))
        OuterReference(steps) =>
          ps.push(
            (
              "outerReference",
              j_obj([("stepsOut", Json::number(steps.to_double()))]),
            ),
          )
        ExprRoot(e) => ps.push(("expression", expr_to_json(e)))
      }
      j_obj([("selection", j_obj(ps))])
    }
    ScalarFunction(sf) => {
      let ps : Array[(String, Json)] = [
        ("functionReference", Json::number(sf.function_reference.to_double())),
        ("outputType", type_to_json(sf.output_type)),
        ("arguments", Json::array(sf.arguments.map(func_arg_to_json))),
      ]
      if sf.options.length() > 0 {
        ps.push(
          (
            "options",
            Json::array(
              sf.options.map(fn(o) {
                j_obj([
                  ("name", Json::string(o.name)),
                  ("preference", Json::array(o.preference.map(Json::string))),
                ])
              }),
            ),
          ),
        )
      }
      j_obj([("scalarFunction", j_obj(ps))])
    }
    IfThen(it) =>
      j_obj([
        (
          "ifThen",
          j_obj([
            (
              "ifs",
              Json::array(
                it.ifs.map(fn(c) {
                  j_obj([
                    ("if", expr_to_json(c.if_expr)),
                    ("then", expr_to_json(c.then_expr)),
                  ])
                }),
              ),
            ),
            ("else", expr_to_json(it.else_expr)),
          ]),
        ),
      ])
    Cast(c) =>
      j_obj([
        (
          "cast",
          j_obj([
            ("type", type_to_json(c.target_type)),
            ("input", expr_to_json(c.input)),
            (
              "failureBehavior",
              Json::number(c.failure_behavior.to_proto_int().to_double()),
            ),
          ]),
        ),
      ])
    SingularOrList(sol) =>
      j_obj([
        (
          "singularOrList",
          j_obj([
            ("value", expr_to_json(sol.value)),
            ("options", Json::array(sol.options.map(expr_to_json))),
          ]),
        ),
      ])
  }
}

///|
fn sort_field_to_json(sf : SortField) -> Json {
  j_obj([
    ("expr", expr_to_json(sf.expr)),
    ("direction", Json::number(sf.direction.to_proto_int().to_double())),
  ])
}

///|
fn rel_common_to_json(c : RelCommon) -> Json {
  let ps : Array[(String, Json)] = []
  match c.emit_kind {
    Direct => ps.push(("direct", j_obj([])))
    Emit(m) =>
      ps.push(
        (
          "emit",
          j_obj([
            (
              "outputMapping",
              Json::array(m.map(fn(i) { Json::number(i.to_double()) })),
            ),
          ]),
        ),
      )
  }
  match c.hint {
    Some(h) => {
      let hps : Array[(String, Json)] = []
      if h.alias_name.length() > 0 {
        hps.push(("alias", Json::string(h.alias_name)))
      }
      if h.output_names.length() > 0 {
        hps.push(("outputNames", Json::array(h.output_names.map(Json::string))))
      }
      match h.row_count {
        Some(rc) => hps.push(("stats", j_obj([("rowCount", Json::number(rc))])))
        None => ()
      }
      ps.push(("hint", j_obj(hps)))
    }
    None => ()
  }
  j_obj(ps)
}

///|
fn named_struct_to_json(ns : NamedStruct) -> Json {
  j_obj([
    ("names", Json::array(ns.names.map(Json::string))),
    (
      "struct",
      j_obj([
        ("types", Json::array(ns.types.map(type_to_json))),
        ("nullability", Json::string(nullability_to_str(ns.nullability))),
      ]),
    ),
  ])
}

///|
fn rel_to_json(rel : Rel) -> Json {
  match rel {
    Read(rd) => {
      let ps : Array[(String, Json)] = [
        ("common", rel_common_to_json(rd.common)),
        ("baseSchema", named_struct_to_json(rd.base_schema)),
      ]
      match rd.filter {
        Some(f) => ps.push(("filter", expr_to_json(f)))
        None => ()
      }
      match rd.read_type {
        NamedTable(ns) =>
          ps.push(
            (
              "namedTable",
              j_obj([("names", Json::array(ns.map(Json::string)))]),
            ),
          )
        VirtualTable(rows) =>
          ps.push(
            (
              "virtualTable",
              j_obj([
                (
                  "expressions",
                  Json::array(
                    rows.map(fn(r) {
                      j_obj([("fields", Json::array(r.map(expr_to_json)))])
                    }),
                  ),
                ),
              ]),
            ),
          )
        LocalFiles(items) =>
          ps.push(
            (
              "localFiles",
              j_obj([
                (
                  "items",
                  Json::array(
                    items.map(fn(it) {
                      let fmt_pair = match it.format {
                        Parquet => ("parquet", j_obj([]))
                        Arrow => ("arrow", j_obj([]))
                        Orc => ("orc", j_obj([]))
                        Text(d) =>
                          ("text", j_obj([("fieldDelimiter", Json::string(d))]))
                      }
                      j_obj([
                        ("uriFile", Json::string(it.uri_file)),
                        (
                          "partitionIndex",
                          Json::string(it.partition_index.to_string()),
                        ),
                        ("start", Json::string(it.start.to_string())),
                        ("length", Json::string(it.length.to_string())),
                        fmt_pair,
                      ])
                    }),
                  ),
                ),
              ]),
            ),
          )
      }
      j_obj([("read", j_obj(ps))])
    }
    Filter(fl) =>
      j_obj([
        (
          "filter",
          j_obj([
            ("common", rel_common_to_json(fl.common)),
            ("input", rel_to_json(fl.input)),
            ("condition", expr_to_json(fl.condition)),
          ]),
        ),
      ])
    Project(pr) =>
      j_obj([
        (
          "project",
          j_obj([
            ("common", rel_common_to_json(pr.common)),
            ("input", rel_to_json(pr.input)),
            ("expressions", Json::array(pr.expressions.map(expr_to_json))),
          ]),
        ),
      ])
    Join(jn) => {
      let ps : Array[(String, Json)] = [
        ("common", rel_common_to_json(jn.common)),
        ("left", rel_to_json(jn.left)),
        ("right", rel_to_json(jn.right)),
        ("type", Json::number(jn.join_type.to_proto_int().to_double())),
      ]
      match jn.expression {
        Some(e) => ps.push(("expression", expr_to_json(e)))
        None => ()
      }
      match jn.post_join_filter {
        Some(e) => ps.push(("postJoinFilter", expr_to_json(e)))
        None => ()
      }
      j_obj([("join", j_obj(ps))])
    }
    Cross(cr) =>
      j_obj([
        (
          "cross",
          j_obj([
            ("common", rel_common_to_json(cr.common)),
            ("left", rel_to_json(cr.left)),
            ("right", rel_to_json(cr.right)),
          ]),
        ),
      ])
    Fetch(fe) => {
      let ps : Array[(String, Json)] = [
        ("common", rel_common_to_json(fe.common)),
        ("input", rel_to_json(fe.input)),
      ]
      match fe.offset_expr {
        Some(e) => ps.push(("offsetExpr", expr_to_json(e)))
        None => ()
      }
      match fe.count_expr {
        Some(e) => ps.push(("countExpr", expr_to_json(e)))
        None => ()
      }
      j_obj([("fetch", j_obj(ps))])
    }
    Aggregate(ag) =>
      j_obj([
        (
          "aggregate",
          j_obj([
            ("common", rel_common_to_json(ag.common)),
            ("input", rel_to_json(ag.input)),
            (
              "groupings",
              Json::array(
                ag.groupings.map(fn(g) {
                  j_obj([
                    (
                      "expressionReferences",
                      Json::array(
                        g.expression_references.map(fn(u) {
                          Json::number(u.to_double())
                        }),
                      ),
                    ),
                  ])
                }),
              ),
            ),
            (
              "measures",
              Json::array(
                ag.measures.map(fn(m) {
                  let mps : Array[(String, Json)] = [
                    (
                      "measure",
                      j_obj([
                        (
                          "functionReference",
                          Json::number(m.measure.function_reference.to_double()),
                        ),
                        (
                          "arguments",
                          Json::array(m.measure.arguments.map(func_arg_to_json)),
                        ),
                        ("outputType", type_to_json(m.measure.output_type)),
                        (
                          "phase",
                          Json::number(
                            m.measure.phase.to_proto_int().to_double(),
                          ),
                        ),
                        (
                          "invocation",
                          Json::number(
                            m.measure.invocation.to_proto_int().to_double(),
                          ),
                        ),
                        (
                          "sorts",
                          Json::array(m.measure.sorts.map(sort_field_to_json)),
                        ),
                      ]),
                    ),
                  ]
                  match m.filter {
                    Some(f) => mps.push(("filter", expr_to_json(f)))
                    None => ()
                  }
                  j_obj(mps)
                }),
              ),
            ),
            (
              "groupingExpressions",
              Json::array(ag.grouping_expressions.map(expr_to_json)),
            ),
          ]),
        ),
      ])
    Sort(so) =>
      j_obj([
        (
          "sort",
          j_obj([
            ("common", rel_common_to_json(so.common)),
            ("input", rel_to_json(so.input)),
            ("sorts", Json::array(so.sorts.map(sort_field_to_json))),
          ]),
        ),
      ])
    Set(st) =>
      j_obj([
        (
          "set",
          j_obj([
            ("common", rel_common_to_json(st.common)),
            ("inputs", Json::array(st.inputs.map(rel_to_json))),
            ("op", Json::number(st.op.to_proto_int().to_double())),
          ]),
        ),
      ])
    TopN(tn) => {
      let ps : Array[(String, Json)] = [
        ("common", rel_common_to_json(tn.common)),
        ("input", rel_to_json(tn.input)),
        ("sorts", Json::array(tn.sorts.map(sort_field_to_json))),
        ("mode", Json::number(tn.mode.to_proto_int().to_double())),
      ]
      match tn.offset {
        Some(e) => ps.push(("offset", expr_to_json(e)))
        None => ()
      }
      match tn.count {
        Some(e) => ps.push(("count", expr_to_json(e)))
        None => ()
      }
      j_obj([("topN", j_obj(ps))])
    }
  }
}

///|
pub fn plan_to_json(plan : Plan) -> Json {
  let ver = j_obj([
    ("majorNumber", Json::number(plan.version.major_number.to_double())),
    ("minorNumber", Json::number(plan.version.minor_number.to_double())),
    ("patchNumber", Json::number(plan.version.patch_number.to_double())),
    ("gitHash", Json::string(plan.version.git_hash)),
    ("producer", Json::string(plan.version.producer)),
  ])
  let urns = Json::array(
    plan.extension_urns.map(fn(u) {
      j_obj([
        ("extensionUrnAnchor", Json::number(u.extension_urn_anchor.to_double())),
        ("urn", Json::string(u.urn)),
      ])
    }),
  )
  let exts = Json::array(
    plan.extensions.map(fn(e) {
      match e {
        ExtensionType(u, a, n) =>
          j_obj([
            (
              "extensionType",
              j_obj([
                ("extensionUrnReference", Json::number(u.to_double())),
                ("typeAnchor", Json::number(a.to_double())),
                ("name", Json::string(n)),
              ]),
            ),
          ])
        ExtensionTypeVariation(u, a, n) =>
          j_obj([
            (
              "extensionTypeVariation",
              j_obj([
                ("extensionUrnReference", Json::number(u.to_double())),
                ("typeVariationAnchor", Json::number(a.to_double())),
                ("name", Json::string(n)),
              ]),
            ),
          ])
        ExtensionFunction(u, a, n) =>
          j_obj([
            (
              "extensionFunction",
              j_obj([
                ("extensionUrnReference", Json::number(u.to_double())),
                ("functionAnchor", Json::number(a.to_double())),
                ("name", Json::string(n)),
              ]),
            ),
          ])
      }
    }),
  )
  let rels = Json::array(
    plan.relations.map(fn(pr) {
      match pr {
        Rel(r) => j_obj([("rel", rel_to_json(r))])
        Root(rr) =>
          j_obj([
            (
              "root",
              j_obj([
                ("input", rel_to_json(rr.input)),
                ("names", Json::array(rr.names.map(Json::string))),
              ]),
            ),
          ])
      }
    }),
  )
  j_obj([
    ("version", ver),
    ("extensionUrns", urns),
    ("extensions", exts),
    ("relations", rels),
    ("expectedTypeUrls", Json::array(plan.expected_type_urls.map(Json::string))),
  ])
}

///|
pub fn plan_to_json_string(plan : Plan, indent~ : Int32 = 2) -> String {
  plan_to_json(plan).stringify(indent~)
}

// --- JSON Deserialization ---

///|
fn as_obj(j : Json, ctx : String) -> Map[String, Json] raise JsonCodecError {
  match j {
    Object(o) => o
    _ => raise ExpectedObject(ctx)
  }
}

///|
fn as_arr(j : Json, ctx : String) -> Array[Json] raise JsonCodecError {
  match j {
    Array(a) => a
    _ => raise ExpectedArray(ctx)
  }
}

///|
fn as_str(j : Json, ctx : String) -> String raise JsonCodecError {
  match j {
    String(s) => s
    _ => raise ExpectedString(ctx)
  }
}

///|
fn as_num(j : Json, ctx : String) -> Double raise JsonCodecError {
  match j {
    Number(n, ..) => n
    _ => raise ExpectedNumber(ctx)
  }
}

///|
fn as_bool(j : Json, ctx : String) -> Bool raise JsonCodecError {
  match j {
    True => true
    False => false
    _ => raise ExpectedBool(ctx)
  }
}

///|
fn parse_dec_i64(s : String) -> Int64? {
  if s.length() == 0 {
    return None
  }
  let mut idx = 0
  let mut neg = false
  if s[0] == '-' {
    neg = true
    idx = 1
  } else if s[0] == '+' {
    idx = 1
  }
  if idx >= s.length() {
    return None
  }
  let mut acc = 0L
  while idx < s.length() {
    let ch = s[idx].to_int()
    if ch < 48 || ch > 57 {
      return None
    }
    acc = acc * 10L + (ch - 48).to_int64()
    idx += 1
  }
  Some(if neg { -acc } else { acc })
}

///|
fn parse_dec_u64(s : String) -> UInt64? {
  if s.length() == 0 {
    return None
  }
  let mut acc = 0UL
  for i = 0; i < s.length(); i = i + 1 {
    let ch = s[i].to_int()
    if ch < 48 || ch > 57 {
      return None
    }
    acc = acc * 10UL + (ch - 48).to_uint64()
  }
  Some(acc)
}

///|
fn as_i64(j : Json, ctx : String) -> Int64 raise JsonCodecError {
  match j {
    String(s) =>
      match parse_dec_i64(s) {
        Some(v) => v
        None => raise InvalidValue("\{ctx}: \{s}")
      }
    Number(n, ..) => n.to_int64()
    _ => raise ExpectedNumber(ctx)
  }
}

///|
fn as_u64(j : Json, ctx : String) -> UInt64 raise JsonCodecError {
  match j {
    String(s) =>
      match parse_dec_u64(s) {
        Some(v) => v
        None => raise InvalidValue("\{ctx}: \{s}")
      }
    Number(n, ..) => n.to_int64().reinterpret_as_uint64()
    _ => raise ExpectedNumber(ctx)
  }
}

///|
fn get_opt_str(m : Map[String, Json], k : String) -> String {
  match m.get(k) {
    Some(String(s)) => s
    _ => ""
  }
}

///|
fn get_opt_int(m : Map[String, Json], k : String, def : Int32) -> Int32 {
  match m.get(k) {
    Some(Number(n, ..)) => n.to_int()
    _ => def
  }
}

///|
fn get_nullability(m : Map[String, Json]) -> Nullability {
  match m.get("nullability") {
    Some(String(s)) => nullability_from_str(s)
    Some(Number(n, ..)) => Nullability::from_proto_int(n.to_int())
    _ => Unspecified
  }
}

///|
fn type_from_json(j : Json) -> Type raise JsonCodecError {
  let o = as_obj(j, "Type")
  if o.contains("bool") {
    Bool(get_nullability(as_obj(o["bool"], "Type.bool")))
  } else if o.contains("i8") {
    I8(get_nullability(as_obj(o["i8"], "Type.i8")))
  } else if o.contains("i16") {
    I16(get_nullability(as_obj(o["i16"], "Type.i16")))
  } else if o.contains("i32") {
    I32(get_nullability(as_obj(o["i32"], "Type.i32")))
  } else if o.contains("i64") {
    I64(get_nullability(as_obj(o["i64"], "Type.i64")))
  } else if o.contains("fp32") {
    Fp32(get_nullability(as_obj(o["fp32"], "Type.fp32")))
  } else if o.contains("fp64") {
    Fp64(get_nullability(as_obj(o["fp64"], "Type.fp64")))
  } else if o.contains("string") {
    Str(get_nullability(as_obj(o["string"], "Type.string")))
  } else if o.contains("binary") {
    Binary(get_nullability(as_obj(o["binary"], "Type.binary")))
  } else if o.contains("date") {
    Date(get_nullability(as_obj(o["date"], "Type.date")))
  } else if o.contains("decimal") {
    let d = as_obj(o["decimal"], "Type.decimal")
    Decimal(
      get_opt_int(d, "precision", 10),
      get_opt_int(d, "scale", 0),
      get_nullability(d),
    )
  } else if o.contains("precisionTimestamp") {
    let d = as_obj(o["precisionTimestamp"], "Type.precisionTimestamp")
    Timestamp(get_opt_int(d, "precision", 6), get_nullability(d))
  } else if o.contains("precisionTimestampTz") {
    let d = as_obj(o["precisionTimestampTz"], "Type.precisionTimestampTz")
    TimestampTz(get_opt_int(d, "precision", 6), get_nullability(d))
  } else if o.contains("struct") {
    let d = as_obj(o["struct"], "Type.struct")
    let ts : Array[Type] = []
    match d.get("types") {
      Some(a) =>
        for item in as_arr(a, "Type.struct.types") {
          ts.push(type_from_json(item))
        }
      None => ()
    }
    Struct(ts, get_nullability(d))
  } else if o.contains("list") {
    let d = as_obj(o["list"], "Type.list")
    match d.get("type") {
      Some(el) => List(type_from_json(el), get_nullability(d))
      None => raise MissingKey("Type.list.type")
    }
  } else if o.contains("map") {
    let d = as_obj(o["map"], "Type.map")
    match (d.get("key"), d.get("value")) {
      (Some(k), Some(v)) =>
        Map(type_from_json(k), type_from_json(v), get_nullability(d))
      _ => raise MissingKey("Type.map.key/value")
    }
  } else if o.contains("userDefined") {
    let d = as_obj(o["userDefined"], "Type.userDefined")
    UserDefined(
      get_opt_int(d, "typeReference", 0).reinterpret_as_uint(),
      get_nullability(d),
    )
  } else {
    raise InvalidValue("unknown Type kind")
  }
}

///|
fn literal_from_json(j : Json) -> Literal raise JsonCodecError {
  let o = as_obj(j, "Literal")
  let nullable = match o.get("nullable") {
    Some(b) => as_bool(b, "Literal.nullable")
    None => false
  }
  let val : LiteralValue = if o.contains("boolean") {
    Bool(as_bool(o["boolean"], "Literal.boolean"))
  } else if o.contains("i8") {
    I8(as_num(o["i8"], "Literal.i8").to_int())
  } else if o.contains("i16") {
    I16(as_num(o["i16"], "Literal.i16").to_int())
  } else if o.contains("i32") {
    I32(as_num(o["i32"], "Literal.i32").to_int())
  } else if o.contains("i64") {
    I64(as_i64(o["i64"], "Literal.i64"))
  } else if o.contains("fp32") {
    Fp32(Float::from_double(as_num(o["fp32"], "Literal.fp32")))
  } else if o.contains("fp64") {
    Fp64(as_num(o["fp64"], "Literal.fp64"))
  } else if o.contains("string") {
    Str(as_str(o["string"], "Literal.string"))
  } else if o.contains("binary") {
    let hx = as_str(o["binary"], "Literal.binary")
    let b = hex_to_bytes(hx) catch {
      _ => raise InvalidValue("Literal.binary hex")
    }
    Binary(b)
  } else if o.contains("date") {
    Date(as_num(o["date"], "Literal.date").to_int())
  } else if o.contains("precisionTimestamp") {
    let d = as_obj(o["precisionTimestamp"], "Literal.precisionTimestamp")
    Timestamp(
      get_opt_int(d, "precision", 6),
      as_i64(d["value"], "Literal.ts.value"),
    )
  } else if o.contains("precisionTimestampTz") {
    let d = as_obj(o["precisionTimestampTz"], "Literal.precisionTimestampTz")
    TimestampTz(
      get_opt_int(d, "precision", 6),
      as_i64(d["value"], "Literal.tstz.value"),
    )
  } else if o.contains("null") {
    return { value: Null(type_from_json(o["null"])), nullable: true, }
  } else if o.contains("struct") {
    let d = as_obj(o["struct"], "Literal.struct")
    let fs : Array[Literal] = []
    match d.get("fields") {
      Some(a) =>
        for item in as_arr(a, "Literal.struct.fields") {
          fs.push(literal_from_json(item))
        }
      None => ()
    }
    Struct(fs)
  } else if o.contains("list") {
    let d = as_obj(o["list"], "Literal.list")
    let vs : Array[Literal] = []
    match d.get("values") {
      Some(a) =>
        for item in as_arr(a, "Literal.list.values") {
          vs.push(literal_from_json(item))
        }
      None => ()
    }
    List(vs)
  } else if o.contains("emptyList") {
    let d = as_obj(o["emptyList"], "Literal.emptyList")
    EmptyList(type_from_json(d["type"]))
  } else {
    raise InvalidValue("unknown Literal variant")
  }
  { value: val, nullable, }
}

///|
fn segment_from_json(j : Json) -> ReferenceSegment raise JsonCodecError {
  let o = as_obj(j, "ReferenceSegment")
  if o.contains("structField") {
    let d = as_obj(o["structField"], "structField")
    let child = match d.get("child") {
      Some(c) => Some(segment_from_json(c))
      None => None
    }
    StructField(get_opt_int(d, "field", 0), child)
  } else if o.contains("listElement") {
    let d = as_obj(o["listElement"], "listElement")
    let child = match d.get("child") {
      Some(c) => Some(segment_from_json(c))
      None => None
    }
    ListElement(get_opt_int(d, "offset", 0), child)
  } else if o.contains("mapKey") {
    let d = as_obj(o["mapKey"], "mapKey")
    let child = match d.get("child") {
      Some(c) => Some(segment_from_json(c))
      None => None
    }
    MapKey(literal_from_json(d["mapKey"]), child)
  } else {
    raise InvalidValue("unknown ReferenceSegment")
  }
}

///|
fn func_arg_from_json(j : Json) -> FunctionArgument raise JsonCodecError {
  let o = as_obj(j, "FunctionArgument")
  if o.contains("value") {
    Value(expr_from_json(o["value"]))
  } else if o.contains("type") {
    TypeArg(type_from_json(o["type"]))
  } else if o.contains("enum") {
    EnumArg(as_str(o["enum"], "FunctionArgument.enum"))
  } else {
    raise InvalidValue("unknown FunctionArgument")
  }
}

///|
fn expr_from_json(j : Json) -> Expression raise JsonCodecError {
  let o = as_obj(j, "Expression")
  if o.contains("literal") {
    Literal(literal_from_json(o["literal"]))
  } else if o.contains("selection") {
    let d = as_obj(o["selection"], "selection")
    let seg = match d.get("directReference") {
      Some(dr) => segment_from_json(dr)
      None => raise MissingKey("selection.directReference")
    }
    let root : ReferenceRoot = if d.contains("outerReference") {
      let od = as_obj(d["outerReference"], "outerReference")
      OuterReference(get_opt_int(od, "stepsOut", 1).reinterpret_as_uint())
    } else if d.contains("expression") {
      ExprRoot(expr_from_json(d["expression"]))
    } else {
      RootReference
    }
    Selection({ segment: seg, root, })
  } else if o.contains("scalarFunction") {
    let d = as_obj(o["scalarFunction"], "scalarFunction")
    let args : Array[FunctionArgument] = []
    match d.get("arguments") {
      Some(a) =>
        for item in as_arr(a, "scalarFunction.arguments") {
          args.push(func_arg_from_json(item))
        }
      None => ()
    }
    let opts : Array[FunctionOption] = []
    match d.get("options") {
      Some(a) =>
        for item in as_arr(a, "scalarFunction.options") {
          let om = as_obj(item, "FunctionOption")
          let prefs : Array[String] = []
          match om.get("preference") {
            Some(pa) =>
              for p in as_arr(pa, "FunctionOption.preference") {
                prefs.push(as_str(p, "preference"))
              }
            None => ()
          }
          opts.push({ name: get_opt_str(om, "name"), preference: prefs, })
        }
      None => ()
    }
    ScalarFunction({
      function_reference: get_opt_int(d, "functionReference", 0).reinterpret_as_uint(),
      arguments: args,
      options: opts,
      output_type: type_from_json(d["outputType"]),
    })
  } else if o.contains("ifThen") {
    let d = as_obj(o["ifThen"], "ifThen")
    let ifs : Array[IfClause] = []
    for item in as_arr(d["ifs"], "ifThen.ifs") {
      let cm = as_obj(item, "IfClause")
      ifs.push({
        if_expr: expr_from_json(cm["if"]),
        then_expr: expr_from_json(cm["then"]),
      })
    }
    IfThen({ ifs, else_expr: expr_from_json(d["else"]), })
  } else if o.contains("cast") {
    let d = as_obj(o["cast"], "cast")
    Cast({
      target_type: type_from_json(d["type"]),
      input: expr_from_json(d["input"]),
      failure_behavior: FailureBehavior::from_proto_int(
        get_opt_int(d, "failureBehavior", 0),
      ),
    })
  } else if o.contains("singularOrList") {
    let d = as_obj(o["singularOrList"], "singularOrList")
    let opts : Array[Expression] = []
    for item in as_arr(d["options"], "singularOrList.options") {
      opts.push(expr_from_json(item))
    }
    SingularOrList({ value: expr_from_json(d["value"]), options: opts, })
  } else {
    raise InvalidValue("unknown Expression kind")
  }
}

///|
fn sort_field_from_json(j : Json) -> SortField raise JsonCodecError {
  let o = as_obj(j, "SortField")
  {
    expr: expr_from_json(o["expr"]),
    direction: SortDirection::from_proto_int(get_opt_int(o, "direction", 2)),
  }
}

///|
fn rel_common_from_json(j : Json?) -> RelCommon raise JsonCodecError {
  match j {
    None => RelCommon::direct()
    Some(jv) => {
      let o = as_obj(jv, "RelCommon")
      let emit_kind : EmitKind = match o.get("emit") {
        Some(ej) => {
          let em = as_obj(ej, "Emit")
          let m : Array[Int32] = []
          match em.get("outputMapping") {
            Some(a) =>
              for item in as_arr(a, "outputMapping") {
                m.push(as_num(item, "outputMapping item").to_int())
              }
            None => ()
          }
          Emit(m)
        }
        None => Direct
      }
      let hint : RelHint? = match o.get("hint") {
        Some(hj) => {
          let hm = as_obj(hj, "Hint")
          let out_names : Array[String] = []
          match hm.get("outputNames") {
            Some(a) =>
              for item in as_arr(a, "outputNames") {
                out_names.push(as_str(item, "outputName"))
              }
            None => ()
          }
          let rc = match hm.get("stats") {
            Some(sj) => {
              let sm = as_obj(sj, "Stats")
              match sm.get("rowCount") {
                Some(r) => Some(as_num(r, "rowCount"))
                None => None
              }
            }
            None => None
          }
          Some({
            alias_name: get_opt_str(hm, "alias"),
            output_names: out_names,
            row_count: rc,
          })
        }
        None => None
      }
      { emit_kind, hint, }
    }
  }
}

///|
fn named_struct_from_json(j : Json) -> NamedStruct raise JsonCodecError {
  let o = as_obj(j, "NamedStruct")
  let names : Array[String] = []
  match o.get("names") {
    Some(a) =>
      for item in as_arr(a, "NamedStruct.names") {
        names.push(as_str(item, "name"))
      }
    None => ()
  }
  let types : Array[Type] = []
  let mut nullability : Nullability = Required
  match o.get("struct") {
    Some(sj) => {
      let sm = as_obj(sj, "NamedStruct.struct")
      nullability = get_nullability(sm)
      match sm.get("types") {
        Some(a) =>
          for item in as_arr(a, "NamedStruct.struct.types") {
            types.push(type_from_json(item))
          }
        None => ()
      }
    }
    None => ()
  }
  { names, types, nullability, }
}

///|
fn rel_from_json(j : Json) -> Rel raise JsonCodecError {
  let o = as_obj(j, "Rel")
  if o.contains("read") {
    let d = as_obj(o["read"], "ReadRel")
    let common = rel_common_from_json(d.get("common"))
    let base_schema = named_struct_from_json(d["baseSchema"])
    let filter = match d.get("filter") {
      Some(f) => Some(expr_from_json(f))
      None => None
    }
    let read_type : ReadType = if d.contains("namedTable") {
      let nt = as_obj(d["namedTable"], "namedTable")
      let ns : Array[String] = []
      for item in as_arr(nt["names"], "namedTable.names") {
        ns.push(as_str(item, "table name"))
      }
      NamedTable(ns)
    } else if d.contains("virtualTable") {
      let vt = as_obj(d["virtualTable"], "virtualTable")
      let rows : Array[Array[Expression]] = []
      match vt.get("expressions") {
        Some(a) =>
          for item in as_arr(a, "virtualTable.expressions") {
            let rm = as_obj(item, "VirtualTable row")
            let row : Array[Expression] = []
            for f in as_arr(rm["fields"], "VirtualTable fields") {
              row.push(expr_from_json(f))
            }
            rows.push(row)
          }
        None => ()
      }
      VirtualTable(rows)
    } else if d.contains("localFiles") {
      let lf = as_obj(d["localFiles"], "localFiles")
      let items : Array[FileItem] = []
      for item in as_arr(lf["items"], "localFiles.items") {
        let im = as_obj(item, "FileItem")
        let fmt : LocalFileFormat = if im.contains("arrow") {
          Arrow
        } else if im.contains("orc") {
          Orc
        } else if im.contains("text") {
          let tm = as_obj(im["text"], "text")
          Text(get_opt_str(tm, "fieldDelimiter"))
        } else {
          Parquet
        }
        items.push({
          uri_file: get_opt_str(im, "uriFile"),
          partition_index: match im.get("partitionIndex") {
            Some(v) => as_u64(v, "partitionIndex")
            None => 0UL
          },
          start: match im.get("start") {
            Some(v) => as_u64(v, "start")
            None => 0UL
          },
          length: match im.get("length") {
            Some(v) => as_u64(v, "length")
            None => 0UL
          },
          format: fmt,
        })
      }
      LocalFiles(items)
    } else {
      NamedTable([])
    }
    Read({ common, base_schema, filter, read_type, })
  } else if o.contains("filter") {
    let d = as_obj(o["filter"], "FilterRel")
    Filter({
      common: rel_common_from_json(d.get("common")),
      input: rel_from_json(d["input"]),
      condition: expr_from_json(d["condition"]),
    })
  } else if o.contains("project") {
    let d = as_obj(o["project"], "ProjectRel")
    let exprs : Array[Expression] = []
    for item in as_arr(d["expressions"], "ProjectRel.expressions") {
      exprs.push(expr_from_json(item))
    }
    Project({
      common: rel_common_from_json(d.get("common")),
      input: rel_from_json(d["input"]),
      expressions: exprs,
    })
  } else if o.contains("join") {
    let d = as_obj(o["join"], "JoinRel")
    Join({
      common: rel_common_from_json(d.get("common")),
      left: rel_from_json(d["left"]),
      right: rel_from_json(d["right"]),
      expression: match d.get("expression") {
        Some(e) => Some(expr_from_json(e))
        None => None
      },
      post_join_filter: match d.get("postJoinFilter") {
        Some(e) => Some(expr_from_json(e))
        None => None
      },
      join_type: JoinType::from_proto_int(get_opt_int(d, "type", 1)),
    })
  } else if o.contains("cross") {
    let d = as_obj(o["cross"], "CrossRel")
    Cross({
      common: rel_common_from_json(d.get("common")),
      left: rel_from_json(d["left"]),
      right: rel_from_json(d["right"]),
    })
  } else if o.contains("fetch") {
    let d = as_obj(o["fetch"], "FetchRel")
    Fetch({
      common: rel_common_from_json(d.get("common")),
      input: rel_from_json(d["input"]),
      offset_expr: match d.get("offsetExpr") {
        Some(e) => Some(expr_from_json(e))
        None => None
      },
      count_expr: match d.get("countExpr") {
        Some(e) => Some(expr_from_json(e))
        None => None
      },
    })
  } else if o.contains("aggregate") {
    let d = as_obj(o["aggregate"], "AggregateRel")
    let groupings : Array[Grouping] = []
    match d.get("groupings") {
      Some(a) =>
        for item in as_arr(a, "groupings") {
          let gm = as_obj(item, "Grouping")
          let refs : Array[UInt32] = []
          match gm.get("expressionReferences") {
            Some(ra) =>
              for r in as_arr(ra, "expressionReferences") {
                refs.push(as_num(r, "ref").to_int().reinterpret_as_uint())
              }
            None => ()
          }
          groupings.push({ expression_references: refs, })
        }
      None => ()
    }
    let measures : Array[Measure] = []
    match d.get("measures") {
      Some(a) =>
        for item in as_arr(a, "measures") {
          let mm = as_obj(item, "Measure")
          let am = as_obj(mm["measure"], "AggregateFunction")
          let args : Array[FunctionArgument] = []
          match am.get("arguments") {
            Some(aa) =>
              for arg in as_arr(aa, "agg.arguments") {
                args.push(func_arg_from_json(arg))
              }
            None => ()
          }
          let sorts : Array[SortField] = []
          match am.get("sorts") {
            Some(sa) =>
              for s in as_arr(sa, "agg.sorts") {
                sorts.push(sort_field_from_json(s))
              }
            None => ()
          }
          measures.push({
            measure: {
              function_reference: get_opt_int(am, "functionReference", 0).reinterpret_as_uint(),
              arguments: args,
              options: [],
              sorts,
              phase: AggregationPhase::from_proto_int(
                get_opt_int(am, "phase", 3),
              ),
              invocation: AggregationInvocation::from_proto_int(
                get_opt_int(am, "invocation", 1),
              ),
              output_type: type_from_json(am["outputType"]),
            },
            filter: match mm.get("filter") {
              Some(f) => Some(expr_from_json(f))
              None => None
            },
          })
        }
      None => ()
    }
    let grouping_expressions : Array[Expression] = []
    match d.get("groupingExpressions") {
      Some(a) =>
        for item in as_arr(a, "groupingExpressions") {
          grouping_expressions.push(expr_from_json(item))
        }
      None => ()
    }
    Aggregate({
      common: rel_common_from_json(d.get("common")),
      input: rel_from_json(d["input"]),
      groupings,
      measures,
      grouping_expressions,
    })
  } else if o.contains("sort") {
    let d = as_obj(o["sort"], "SortRel")
    let sorts : Array[SortField] = []
    for item in as_arr(d["sorts"], "SortRel.sorts") {
      sorts.push(sort_field_from_json(item))
    }
    Sort({
      common: rel_common_from_json(d.get("common")),
      input: rel_from_json(d["input"]),
      sorts,
    })
  } else if o.contains("set") {
    let d = as_obj(o["set"], "SetRel")
    let inputs : Array[Rel] = []
    for item in as_arr(d["inputs"], "SetRel.inputs") {
      inputs.push(rel_from_json(item))
    }
    Set({
      common: rel_common_from_json(d.get("common")),
      inputs,
      op: SetOp::from_proto_int(get_opt_int(d, "op", 6)),
    })
  } else if o.contains("topN") {
    let d = as_obj(o["topN"], "TopNRel")
    let sorts : Array[SortField] = []
    for item in as_arr(d["sorts"], "TopNRel.sorts") {
      sorts.push(sort_field_from_json(item))
    }
    TopN({
      common: rel_common_from_json(d.get("common")),
      input: rel_from_json(d["input"]),
      sorts,
      offset: match d.get("offset") {
        Some(e) => Some(expr_from_json(e))
        None => None
      },
      count: match d.get("count") {
        Some(e) => Some(expr_from_json(e))
        None => None
      },
      mode: FetchMode::from_proto_int(get_opt_int(d, "mode", 1)),
    })
  } else {
    raise InvalidValue("unknown Rel kind")
  }
}

///|
pub fn plan_from_json(j : Json) -> Plan raise JsonCodecError {
  let o = as_obj(j, "Plan")
  let version = match o.get("version") {
    Some(vj) => {
      let vm = as_obj(vj, "Version")
      {
        major_number: get_opt_int(vm, "majorNumber", 0).reinterpret_as_uint(),
        minor_number: get_opt_int(vm, "minorNumber", 65).reinterpret_as_uint(),
        patch_number: get_opt_int(vm, "patchNumber", 0).reinterpret_as_uint(),
        git_hash: get_opt_str(vm, "gitHash"),
        producer: get_opt_str(vm, "producer"),
      }
    }
    None => Version::default(producer="")
  }
  let extension_urns : Array[SimpleExtensionURN] = []
  let urn_key = if o.contains("extensionUrns") {
    "extensionUrns"
  } else {
    "extensionUris"
  }
  match o.get(urn_key) {
    Some(a) =>
      for item in as_arr(a, urn_key) {
        let um = as_obj(item, "SimpleExtensionURN")
        let anchor = if um.contains("extensionUrnAnchor") {
          get_opt_int(um, "extensionUrnAnchor", 0)
        } else {
          get_opt_int(um, "extensionUriAnchor", 0)
        }
        let urn = if um.contains("urn") {
          get_opt_str(um, "urn")
        } else {
          get_opt_str(um, "uri")
        }
        extension_urns.push({
          extension_urn_anchor: anchor.reinterpret_as_uint(),
          urn,
        })
      }
    None => ()
  }
  let extensions : Array[SimpleExtensionDecl] = []
  match o.get("extensions") {
    Some(a) =>
      for item in as_arr(a, "extensions") {
        let em = as_obj(item, "SimpleExtensionDeclaration")
        if em.contains("extensionFunction") {
          let fm = as_obj(em["extensionFunction"], "extensionFunction")
          let uref = if fm.contains("extensionUrnReference") {
            get_opt_int(fm, "extensionUrnReference", 0)
          } else {
            get_opt_int(fm, "extensionUriReference", 0)
          }
          extensions.push(
            ExtensionFunction(
              uref.reinterpret_as_uint(),
              get_opt_int(fm, "functionAnchor", 0).reinterpret_as_uint(),
              get_opt_str(fm, "name"),
            ),
          )
        } else if em.contains("extensionType") {
          let tm = as_obj(em["extensionType"], "extensionType")
          extensions.push(
            ExtensionType(
              get_opt_int(tm, "extensionUrnReference", 0).reinterpret_as_uint(),
              get_opt_int(tm, "typeAnchor", 0).reinterpret_as_uint(),
              get_opt_str(tm, "name"),
            ),
          )
        } else if em.contains("extensionTypeVariation") {
          let vm = as_obj(
            em["extensionTypeVariation"],
            "extensionTypeVariation",
          )
          extensions.push(
            ExtensionTypeVariation(
              get_opt_int(vm, "extensionUrnReference", 0).reinterpret_as_uint(),
              get_opt_int(vm, "typeVariationAnchor", 0).reinterpret_as_uint(),
              get_opt_str(vm, "name"),
            ),
          )
        }
      }
    None => ()
  }
  let relations : Array[PlanRel] = []
  match o.get("relations") {
    Some(a) =>
      for item in as_arr(a, "relations") {
        let rm = as_obj(item, "PlanRel")
        if rm.contains("root") {
          let rrm = as_obj(rm["root"], "RelRoot")
          let names : Array[String] = []
          match rrm.get("names") {
            Some(na) =>
              for n in as_arr(na, "RelRoot.names") {
                names.push(as_str(n, "root name"))
              }
            None => ()
          }
          relations.push(Root({ input: rel_from_json(rrm["input"]), names, }))
        } else if rm.contains("rel") {
          relations.push(Rel(rel_from_json(rm["rel"])))
        }
      }
    None => ()
  }
  let expected_type_urls : Array[String] = []
  match o.get("expectedTypeUrls") {
    Some(a) =>
      for item in as_arr(a, "expectedTypeUrls") {
        expected_type_urls.push(as_str(item, "expectedTypeUrl"))
      }
    None => ()
  }
  { version, extension_urns, extensions, relations, expected_type_urls, }
}

///|
pub fn plan_from_json_string(text : String) -> Plan raise JsonCodecError {
  let j = @json.parse(text) catch { err => raise InvalidJson(err.to_string()) }
  plan_from_json(j)
}
