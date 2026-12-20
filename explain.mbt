// Human-readable SQL-style EXPLAIN tree formatter for Substrait Plans.

///|
fn indent_str(depth : Int32) -> String {
  let sb = StringBuilder(capacity=depth * 2)
  for i = 0; i < depth; i = i + 1 {
    sb.write_string("  ")
  }
  sb.to_string()
}

///|
fn fmt_literal(lit : Literal) -> String {
  match lit.value {
    Bool(v) => if v { "true" } else { "false" }
    I8(v) | I16(v) | I32(v) => v.to_string()
    I64(v) => v.to_string()
    Fp32(v) => v.to_string()
    Fp64(v) => v.to_string()
    Str(s) => "'\{s}'"
    Binary(b) => "x'\{bytes_to_hex(b)}'"
    Date(d) => "DATE(\{d})"
    Timestamp(p, v) => "TIMESTAMP<\{p}>(\{v})"
    TimestampTz(p, v) => "TIMESTAMPTZ<\{p}>(\{v})"
    Null(ty) => "NULL::\{ty.short_name()}"
    Struct(fs) => {
      let inner = fs.map(fmt_literal).join(", ")
      "(\{inner})"
    }
    List(vs) => {
      let inner = vs.map(fmt_literal).join(", ")
      "[\{inner}]"
    }
    EmptyList(el) => "[]::list<\{el.short_name()}>"
  }
}

///|
fn fmt_segment(seg : ReferenceSegment) -> String {
  match seg {
    StructField(i, child) =>
      match child {
        Some(c) => "$\{i}.\{fmt_segment(c)}"
        None => "$\{i}"
      }
    ListElement(i, child) =>
      match child {
        Some(c) => "[\{i}].\{fmt_segment(c)}"
        None => "[\{i}]"
      }
    MapKey(k, child) =>
      match child {
        Some(c) => "[\{fmt_literal(k)}].\{fmt_segment(c)}"
        None => "[\{fmt_literal(k)}]"
      }
  }
}

///|
fn resolve_fn(funcs : Map[UInt32, String], anchor : UInt32) -> String {
  match funcs.get(anchor) {
    Some(name) => base_function_name(name)
    None => "fn#\{anchor}"
  }
}

///|
pub fn explain_expr(expr : Expression, funcs : Map[UInt32, String]) -> String {
  match expr {
    Literal(l) => fmt_literal(l)
    Selection(fr) =>
      match fr.root {
        RootReference => fmt_segment(fr.segment)
        OuterReference(steps) => "outer(\{steps}).\{fmt_segment(fr.segment)}"
        ExprRoot(e) => "(\{explain_expr(e, funcs)}).\{fmt_segment(fr.segment)}"
      }
    ScalarFunction(sf) => {
      let name = resolve_fn(funcs, sf.function_reference)
      let args = sf.arguments.map(fn(a) {
        match a {
          Value(e) => explain_expr(e, funcs)
          TypeArg(t) => "type(\{t.short_name()})"
          EnumArg(s) => s
        }
      })
      let joined = args.join(", ")
      "\{name}(\{joined})"
    }
    IfThen(it) => {
      let sb = StringBuilder(capacity=64)
      sb.write_string("CASE")
      for cl in it.ifs {
        sb.write_string(" WHEN ")
        sb.write_string(explain_expr(cl.if_expr, funcs))
        sb.write_string(" THEN ")
        sb.write_string(explain_expr(cl.then_expr, funcs))
      }
      sb.write_string(" ELSE ")
      sb.write_string(explain_expr(it.else_expr, funcs))
      sb.write_string(" END")
      sb.to_string()
    }
    Cast(c) =>
      "CAST(\{explain_expr(c.input, funcs)} AS \{c.target_type.short_name()})"
    SingularOrList(sol) => {
      let opts = sol.options.map(fn(e) { explain_expr(e, funcs) }).join(", ")
      "\{explain_expr(sol.value, funcs)} IN (\{opts})"
    }
  }
}

///|
fn fmt_emit_suffix(common : RelCommon) -> String {
  match common.emit_kind {
    Direct => ""
    Emit(m) => {
      let cols = m.map(fn(i) { "$\{i}" }).join(", ")
      " emit=[\{cols}]"
    }
  }
}

///|
fn fmt_sort_dir(d : SortDirection) -> String {
  match d {
    AscNullsFirst => "ASC NULLS FIRST"
    AscNullsLast => "ASC NULLS LAST"
    DescNullsFirst => "DESC NULLS FIRST"
    DescNullsLast => "DESC NULLS LAST"
    Clustered => "CLUSTERED"
    Unspecified => "ASC"
  }
}

///|
fn fmt_join_type(jt : JoinType) -> String {
  match jt {
    Inner => "INNER"
    Outer => "FULL OUTER"
    Left => "LEFT"
    Right => "RIGHT"
    LeftSemi => "LEFT SEMI"
    LeftAnti => "LEFT ANTI"
    LeftSingle => "LEFT SINGLE"
    RightSemi => "RIGHT SEMI"
    RightAnti => "RIGHT ANTI"
    RightSingle => "RIGHT SINGLE"
    Unspecified => "UNSPECIFIED"
  }
}

///|
fn fmt_set_op(op : SetOp) -> String {
  match op {
    UnionAll => "UNION ALL"
    UnionDistinct => "UNION DISTINCT"
    IntersectionPrimary => "INTERSECT"
    IntersectionMultiset => "INTERSECT MULTISET"
    IntersectionMultisetAll => "INTERSECT ALL"
    MinusPrimary => "EXCEPT"
    MinusPrimaryAll => "EXCEPT ALL"
    MinusMultiset => "EXCEPT MULTISET"
    Unspecified => "UNSPECIFIED"
  }
}

///|
fn write_rel_explain(
  sb : StringBuilder,
  rel : Rel,
  funcs : Map[UInt32, String],
  depth : Int32,
) -> Unit {
  let pad = indent_str(depth)
  let emit = fmt_emit_suffix(rel.common())
  match rel {
    Read(rd) => {
      let src = match rd.read_type {
        NamedTable(names) => names.join(".")
        VirtualTable(rows) => "VirtualTable(\{rows.length()} rows)"
        LocalFiles(items) => "LocalFiles(\{items.length()} files)"
      }
      let cols : Array[String] = []
      for i = 0; i < rd.base_schema.types.length(); i = i + 1 {
        let cname = if i < rd.base_schema.names.length() {
          rd.base_schema.names[i]
        } else {
          "col\{i}"
        }
        cols.push("\{cname}:\{rd.base_schema.types[i].short_name()}")
      }
      let filter_str = match rd.filter {
        Some(f) => " filter=(\{explain_expr(f, funcs)})"
        None => ""
      }
      let col_str = cols.join(", ")
      sb.write_string("\{pad}Read[\{src}] (\{col_str})\{filter_str}\{emit}\n")
    }
    Filter(fl) => {
      sb.write_string(
        "\{pad}Filter[\{explain_expr(fl.condition, funcs)}]\{emit}\n",
      )
      write_rel_explain(sb, fl.input, funcs, depth + 1)
    }
    Project(pr) => {
      let exprs = pr.expressions
        .map(fn(e) { explain_expr(e, funcs) })
        .join(", ")
      sb.write_string("\{pad}Project[\{exprs}]\{emit}\n")
      write_rel_explain(sb, pr.input, funcs, depth + 1)
    }
    Join(jn) => {
      let cond = match jn.expression {
        Some(e) => " on=(\{explain_expr(e, funcs)})"
        None => ""
      }
      let post = match jn.post_join_filter {
        Some(e) => " post=(\{explain_expr(e, funcs)})"
        None => ""
      }
      sb.write_string(
        "\{pad}Join[\{fmt_join_type(jn.join_type)}]\{cond}\{post}\{emit}\n",
      )
      write_rel_explain(sb, jn.left, funcs, depth + 1)
      write_rel_explain(sb, jn.right, funcs, depth + 1)
    }
    Cross(cr) => {
      sb.write_string("\{pad}CrossJoin\{emit}\n")
      write_rel_explain(sb, cr.left, funcs, depth + 1)
      write_rel_explain(sb, cr.right, funcs, depth + 1)
    }
    Aggregate(ag) => {
      let keys = ag.grouping_expressions
        .map(fn(e) { explain_expr(e, funcs) })
        .join(", ")
      let ms = ag.measures
        .map(fn(m) {
          let name = resolve_fn(funcs, m.measure.function_reference)
          let args = m.measure.arguments
            .map(fn(a) {
              match a {
                Value(e) => explain_expr(e, funcs)
                TypeArg(t) => t.short_name()
                EnumArg(s) => s
              }
            })
            .join(", ")
          let flt = match m.filter {
            Some(f) => " FILTER(\{explain_expr(f, funcs)})"
            None => ""
          }
          "\{name}(\{args})\{flt}"
        })
        .join(", ")
      sb.write_string("\{pad}Aggregate[group=(\{keys}), aggs=(\{ms})]\{emit}\n")
      write_rel_explain(sb, ag.input, funcs, depth + 1)
    }
    Sort(so) => {
      let sf = so.sorts
        .map(fn(s) {
          "\{explain_expr(s.expr, funcs)} \{fmt_sort_dir(s.direction)}"
        })
        .join(", ")
      sb.write_string("\{pad}Sort[\{sf}]\{emit}\n")
      write_rel_explain(sb, so.input, funcs, depth + 1)
    }
    Fetch(fe) => {
      let off = match fe.offset_expr {
        Some(e) => explain_expr(e, funcs)
        None => "0"
      }
      let cnt = match fe.count_expr {
        Some(e) => explain_expr(e, funcs)
        None => "ALL"
      }
      sb.write_string("\{pad}Fetch[offset=\{off}, count=\{cnt}]\{emit}\n")
      write_rel_explain(sb, fe.input, funcs, depth + 1)
    }
    TopN(tn) => {
      let sf = tn.sorts
        .map(fn(s) {
          "\{explain_expr(s.expr, funcs)} \{fmt_sort_dir(s.direction)}"
        })
        .join(", ")
      let off = match tn.offset {
        Some(e) => explain_expr(e, funcs)
        None => "0"
      }
      let cnt = match tn.count {
        Some(e) => explain_expr(e, funcs)
        None => "ALL"
      }
      sb.write_string(
        "\{pad}TopN[sorts=(\{sf}), offset=\{off}, count=\{cnt}]\{emit}\n",
      )
      write_rel_explain(sb, tn.input, funcs, depth + 1)
    }
    Set(st) => {
      sb.write_string("\{pad}Set[\{fmt_set_op(st.op)}]\{emit}\n")
      for inp in st.inputs {
        write_rel_explain(sb, inp, funcs, depth + 1)
      }
    }
  }
}

///|
pub fn plan_func_map(plan : Plan) -> Map[UInt32, String] {
  let m : Map[UInt32, String] = Map([])
  for ext in plan.extensions {
    match ext {
      ExtensionFunction(_, anchor, name) => m[anchor] = name
      _ => ()
    }
  }
  m
}

///|
pub fn explain_plan(plan : Plan) -> String {
  let funcs = plan_func_map(plan)
  let sb = StringBuilder(capacity=256)
  sb.write_string(
    "Substrait Plan v\{plan.version.major_number}.\{plan.version.minor_number}.\{plan.version.patch_number}",
  )
  if plan.version.producer.length() > 0 {
    sb.write_string(" (producer: \{plan.version.producer})")
  }
  sb.write_string("\n")
  for pr in plan.relations {
    match pr {
      Root(rr) => {
        let names = rr.names.join(", ")
        sb.write_string("Root[\{names}]\n")
        write_rel_explain(sb, rr.input, funcs, 1)
      }
      Rel(r) => write_rel_explain(sb, r, funcs, 0)
    }
  }
  sb.to_string()
}
