// Static schema inference and structural/type validator for Substrait Plans.

///|
#derive(Eq, Debug)
pub(all) struct ValidationDiagnostic {
  path : String
  code : String
  message : String
}

///|
#derive(Eq, Debug)
pub(all) struct ValidationResult {
  diagnostics : Array[ValidationDiagnostic]
  root_schemas : Array[Array[Type]]
}

///|
pub fn ValidationResult::is_ok(self : ValidationResult) -> Bool {
  self.diagnostics.length() == 0
}

///|
priv struct ValidateCtx {
  urns : Map[UInt32, String]
  funcs : Map[UInt32, String]
  types : Map[UInt32, String]
  diags : Array[ValidationDiagnostic]
}

///|
fn ValidateCtx::err(
  self : ValidateCtx,
  path : String,
  code : String,
  message : String,
) -> Unit {
  self.diags.push({ path, code, message, })
}

///|
fn resolve_segment_type(
  ctx : ValidateCtx,
  ty : Type,
  seg : ReferenceSegment,
  path : String,
) -> Type? {
  match seg {
    StructField(idx, child) =>
      match ty {
        Struct(fs, _) =>
          if idx < 0 || idx >= fs.length() {
            ctx.err(
              path,
              "E_FIELD_OUT_OF_RANGE",
              "struct field index \{idx} out of bounds (len=\{fs.length()})",
            )
            None
          } else {
            let field_ty = fs[idx]
            match child {
              Some(c) =>
                resolve_segment_type(ctx, field_ty, c, "\{path}.$\{idx}")
              None => Some(field_ty)
            }
          }
        _ => {
          ctx.err(
            path,
            "E_NOT_STRUCT",
            "cannot index struct field $\{idx} on \{ty.short_name()}",
          )
          None
        }
      }
    ListElement(idx, child) =>
      match ty {
        List(el, _) =>
          if idx < 0 {
            ctx.err(path, "E_NEGATIVE_INDEX", "negative list index \{idx}")
            None
          } else {
            match child {
              Some(c) => resolve_segment_type(ctx, el, c, "\{path}[\{idx}]")
              None => Some(el.with_nullability(Nullable))
            }
          }
        _ => {
          ctx.err(
            path,
            "E_NOT_LIST",
            "cannot index list element on \{ty.short_name()}",
          )
          None
        }
      }
    MapKey(_, child) =>
      match ty {
        Map(_, val_ty, _) =>
          match child {
            Some(c) => resolve_segment_type(ctx, val_ty, c, "\{path}[key]")
            None => Some(val_ty.with_nullability(Nullable))
          }
        _ => {
          ctx.err(
            path,
            "E_NOT_MAP",
            "cannot index map key on \{ty.short_name()}",
          )
          None
        }
      }
  }
}

///|
fn validate_expr(
  ctx : ValidateCtx,
  expr : Expression,
  input_cols : Array[Type],
  path : String,
) -> Type? {
  match expr {
    Literal(lit) => Some(lit.inferred_type())
    Selection(fr) =>
      match fr.root {
        RootReference => {
          let root_struct = Type::Struct(input_cols, Required)
          resolve_segment_type(ctx, root_struct, fr.segment, path)
        }
        OuterReference(steps) => {
          if steps == 0U {
            ctx.err(
              path, "E_OUTER_STEPS", "outer reference steps_out must be >= 1",
            )
          }
          None
        }
        ExprRoot(base) =>
          match validate_expr(ctx, base, input_cols, "\{path}.base") {
            Some(base_ty) =>
              resolve_segment_type(ctx, base_ty, fr.segment, path)
            None => None
          }
      }
    ScalarFunction(sf) => {
      if !ctx.funcs.contains(sf.function_reference) {
        ctx.err(
          path,
          "E_UNKNOWN_FUNC",
          "undeclared scalar function anchor #\{sf.function_reference}",
        )
      }
      for i = 0; i < sf.arguments.length(); i = i + 1 {
        match sf.arguments[i] {
          Value(arg_e) => {
            let _ = validate_expr(ctx, arg_e, input_cols, "\{path}.arg[\{i}]")
          }
          TypeArg(_) | EnumArg(_) => ()
        }
      }
      Some(sf.output_type)
    }
    IfThen(it) => {
      if it.ifs.length() == 0 {
        ctx.err(
          path, "E_EMPTY_IFTHEN", "IfThen must have at least one IF clause",
        )
      }
      let mut result_ty : Type? = None
      for i = 0; i < it.ifs.length(); i = i + 1 {
        let cl = it.ifs[i]
        match validate_expr(ctx, cl.if_expr, input_cols, "\{path}.if[\{i}]") {
          Some(cond_ty) =>
            if !cond_ty.is_bool() {
              ctx.err(
                "\{path}.if[\{i}]",
                "E_NON_BOOL_COND",
                "IF condition must be bool, got \{cond_ty.short_name()}",
              )
            }
          None => ()
        }
        let then_ty = validate_expr(
          ctx,
          cl.then_expr,
          input_cols,
          "\{path}.then[\{i}]",
        )
        match (result_ty, then_ty) {
          (None, Some(t)) => result_ty = Some(t)
          (Some(prev), Some(curr)) =>
            if !prev.same_base_kind(curr) {
              ctx.err(
                "\{path}.then[\{i}]",
                "E_BRANCH_TYPE_MISMATCH",
                "IF branch type \{curr.short_name()} incompatible with \{prev.short_name()}",
              )
            }
          _ => ()
        }
      }
      let else_ty = validate_expr(ctx, it.else_expr, input_cols, "\{path}.else")
      match (result_ty, else_ty) {
        (None, Some(t)) => Some(t)
        (Some(prev), Some(curr)) => {
          if !prev.same_base_kind(curr) {
            ctx.err(
              "\{path}.else",
              "E_BRANCH_TYPE_MISMATCH",
              "ELSE branch type \{curr.short_name()} incompatible with \{prev.short_name()}",
            )
          }
          Some(
            if prev.nullability() == Nullable || curr.nullability() == Nullable {
              prev.with_nullability(Nullable)
            } else {
              prev
            },
          )
        }
        (Some(prev), None) => Some(prev)
        (None, None) => None
      }
    }
    Cast(c) => {
      let _ = validate_expr(ctx, c.input, input_cols, "\{path}.input")
      Some(c.target_type)
    }
    SingularOrList(sol) => {
      let val_ty = validate_expr(ctx, sol.value, input_cols, "\{path}.value")
      for i = 0; i < sol.options.length(); i = i + 1 {
        let opt_ty = validate_expr(
          ctx,
          sol.options[i],
          input_cols,
          "\{path}.opt[\{i}]",
        )
        match (val_ty, opt_ty) {
          (Some(vt), Some(ot)) =>
            if !vt.same_base_kind(ot) {
              ctx.err(
                "\{path}.opt[\{i}]",
                "E_IN_TYPE_MISMATCH",
                "option type \{ot.short_name()} incompatible with value type \{vt.short_name()}",
              )
            }
          _ => ()
        }
      }
      Some(t_bool(nullability=Nullable))
    }
  }
}

///|
fn apply_emit(
  ctx : ValidateCtx,
  cols : Array[Type],
  common : RelCommon,
  path : String,
) -> Array[Type] {
  match common.emit_kind {
    Direct => cols
    Emit(mapping) => {
      let out : Array[Type] = []
      for i = 0; i < mapping.length(); i = i + 1 {
        let idx = mapping[i]
        if idx < 0 || idx >= cols.length() {
          ctx.err(
            "\{path}.emit[\{i}]",
            "E_EMIT_OUT_OF_RANGE",
            "emit output_mapping index \{idx} out of bounds (input cols=\{cols.length()})",
          )
          out.push(I64(Nullable))
        } else {
          out.push(cols[idx])
        }
      }
      out
    }
  }
}

///|
fn make_all_nullable(cols : Array[Type]) -> Array[Type] {
  cols.map(fn(t) { t.with_nullability(Nullable) })
}

///|
/// These expressions are evaluated once for the relation, outside the
/// input row scope. Non-literal values still need a runtime sign check.
fn validate_window_bound(
  ctx : ValidateCtx,
  bound : Expression?,
  path : String,
) -> Unit {
  guard bound is Some(expr) else { return }
  match validate_expr(ctx, expr, [], path) {
    Some(I8(_) | I16(_) | I32(_) | I64(_)) => ()
    Some(_) =>
      ctx.err(path, "E_WINDOW_TYPE", "expected an integer offset or count")
    None => ()
  }
  if expr is Literal(lit) {
    let negative = match lit.value {
      I8(n) | I16(n) | I32(n) => n < 0
      I64(n) => n < 0L
      _ => false
    }
    if negative {
      ctx.err(path, "E_WINDOW_NEGATIVE", "offset and count cannot be negative")
    }
  }
}

///|
fn validate_rel(ctx : ValidateCtx, rel : Rel, path : String) -> Array[Type] {
  match rel {
    Read(rd) => {
      let expected = rd.base_schema.expected_name_count()
      if rd.base_schema.names.length() != expected {
        ctx.err(
          "\{path}.base_schema",
          "E_SCHEMA_NAME_COUNT",
          "NamedStruct has \{rd.base_schema.names.length()} names, expected \{expected}",
        )
      }
      match rd.read_type {
        NamedTable(ns) =>
          if ns.length() == 0 {
            ctx.err(
              "\{path}.named_table",
              "E_EMPTY_TABLE_NAME",
              "NamedTable.names cannot be empty",
            )
          }
        VirtualTable(rows) =>
          for i = 0; i < rows.length(); i = i + 1 {
            if rows[i].length() != rd.base_schema.types.length() {
              ctx.err(
                "\{path}.virtual_table[\{i}]",
                "E_VIRTUAL_ROW_ARITY",
                "virtual row has \{rows[i].length()} cols, schema expects \{rd.base_schema.types.length()}",
              )
            }
          }
        LocalFiles(items) =>
          if items.length() == 0 {
            ctx.err(
              "\{path}.local_files",
              "E_EMPTY_FILES",
              "LocalFiles.items cannot be empty",
            )
          }
      }
      let base_cols = rd.base_schema.types.copy()
      match rd.filter {
        Some(f) =>
          match validate_expr(ctx, f, base_cols, "\{path}.filter") {
            Some(ty) =>
              if !ty.is_bool() {
                ctx.err(
                  "\{path}.filter",
                  "E_NON_BOOL_FILTER",
                  "ReadRel.filter must evaluate to bool, got \{ty.short_name()}",
                )
              }
            None => ()
          }
        None => ()
      }
      apply_emit(ctx, base_cols, rd.common, path)
    }
    Filter(fl) => {
      let inp_cols = validate_rel(ctx, fl.input, "\{path}.input")
      match validate_expr(ctx, fl.condition, inp_cols, "\{path}.condition") {
        Some(ty) =>
          if !ty.is_bool() {
            ctx.err(
              "\{path}.condition",
              "E_NON_BOOL_FILTER",
              "FilterRel.condition must evaluate to bool, got \{ty.short_name()}",
            )
          }
        None => ()
      }
      apply_emit(ctx, inp_cols, fl.common, path)
    }
    Project(pr) => {
      let inp_cols = validate_rel(ctx, pr.input, "\{path}.input")
      let out = inp_cols.copy()
      for i = 0; i < pr.expressions.length(); i = i + 1 {
        let ty = match
          validate_expr(ctx, pr.expressions[i], inp_cols, "\{path}.expr[\{i}]") {
          Some(t) => t
          None => I64(Nullable)
        }
        out.push(ty)
      }
      apply_emit(ctx, out, pr.common, path)
    }
    Join(jn) => {
      let left_cols = validate_rel(ctx, jn.left, "\{path}.left")
      let right_cols = validate_rel(ctx, jn.right, "\{path}.right")
      let combined : Array[Type] = []
      for t in left_cols {
        combined.push(t)
      }
      for t in right_cols {
        combined.push(t)
      }
      match jn.expression {
        Some(e) =>
          match validate_expr(ctx, e, combined, "\{path}.expression") {
            Some(ty) =>
              if !ty.is_bool() {
                ctx.err(
                  "\{path}.expression",
                  "E_NON_BOOL_JOIN",
                  "JoinRel.expression must evaluate to bool, got \{ty.short_name()}",
                )
              }
            None => ()
          }
        None => ()
      }
      let pre_emit : Array[Type] = match jn.join_type {
        Inner => combined
        Left | LeftSingle => {
          let a = left_cols.copy()
          for t in make_all_nullable(right_cols) {
            a.push(t)
          }
          a
        }
        Right | RightSingle => {
          let a = make_all_nullable(left_cols)
          for t in right_cols {
            a.push(t)
          }
          a
        }
        Outer => {
          let a = make_all_nullable(left_cols)
          for t in make_all_nullable(right_cols) {
            a.push(t)
          }
          a
        }
        LeftSemi | LeftAnti => left_cols.copy()
        RightSemi | RightAnti => right_cols.copy()
        Unspecified => {
          ctx.err(
            path, "E_UNSPECIFIED_JOIN_TYPE", "JoinRel.type cannot be UNSPECIFIED",
          )
          combined
        }
      }
      match jn.post_join_filter {
        Some(pf) =>
          match validate_expr(ctx, pf, pre_emit, "\{path}.post_join_filter") {
            Some(ty) =>
              if !ty.is_bool() {
                ctx.err(
                  "\{path}.post_join_filter",
                  "E_NON_BOOL_FILTER",
                  "JoinRel.post_join_filter must evaluate to bool, got \{ty.short_name()}",
                )
              }
            None => ()
          }
        None => ()
      }
      apply_emit(ctx, pre_emit, jn.common, path)
    }
    Cross(cr) => {
      let left_cols = validate_rel(ctx, cr.left, "\{path}.left")
      let right_cols = validate_rel(ctx, cr.right, "\{path}.right")
      let combined : Array[Type] = []
      for t in left_cols {
        combined.push(t)
      }
      for t in right_cols {
        combined.push(t)
      }
      apply_emit(ctx, combined, cr.common, path)
    }
    Aggregate(ag) => {
      let inp_cols = validate_rel(ctx, ag.input, "\{path}.input")
      if ag.groupings.length() == 0 && ag.measures.length() == 0 {
        ctx.err(
          path, "E_EMPTY_AGG", "AggregateRel must have groupings or measures",
        )
      }
      let grp_types : Array[Type] = []
      for i = 0; i < ag.grouping_expressions.length(); i = i + 1 {
        let ty = match
          validate_expr(
            ctx,
            ag.grouping_expressions[i],
            inp_cols,
            "\{path}.grouping_expr[\{i}]",
          ) {
          Some(t) => t
          None => I64(Nullable)
        }
        grp_types.push(ty)
      }
      for gi = 0; gi < ag.groupings.length(); gi = gi + 1 {
        for r in ag.groupings[gi].expression_references {
          if r.reinterpret_as_int() >= ag.grouping_expressions.length() {
            ctx.err(
              "\{path}.groupings[\{gi}]",
              "E_GROUP_REF_OOB",
              "grouping expression reference \{r} out of range (len=\{ag.grouping_expressions.length()})",
            )
          }
        }
      }
      let out : Array[Type] = []
      // Substrait emits distinct referenced grouping expressions (or all if single grouping)
      if ag.groupings.length() == 1 {
        for r in ag.groupings[0].expression_references {
          let ri = r.reinterpret_as_int()
          if ri >= 0 && ri < grp_types.length() {
            out.push(grp_types[ri])
          }
        }
      } else {
        for gt in grp_types {
          out.push(gt.with_nullability(Nullable))
        }
      }
      for mi = 0; mi < ag.measures.length(); mi = mi + 1 {
        let m = ag.measures[mi]
        if !ctx.funcs.contains(m.measure.function_reference) {
          ctx.err(
            "\{path}.measures[\{mi}]",
            "E_UNKNOWN_FUNC",
            "undeclared aggregate function anchor #\{m.measure.function_reference}",
          )
        }
        for ai = 0; ai < m.measure.arguments.length(); ai = ai + 1 {
          match m.measure.arguments[ai] {
            Value(e) => {
              let _ = validate_expr(
                ctx,
                e,
                inp_cols,
                "\{path}.measures[\{mi}].arg[\{ai}]",
              )
            }
            TypeArg(_) | EnumArg(_) => ()
          }
        }
        match m.filter {
          Some(f) =>
            match
              validate_expr(ctx, f, inp_cols, "\{path}.measures[\{mi}].filter") {
              Some(ty) =>
                if !ty.is_bool() {
                  ctx.err(
                    "\{path}.measures[\{mi}].filter",
                    "E_NON_BOOL_FILTER",
                    "Measure.filter must evaluate to bool, got \{ty.short_name()}",
                  )
                }
              None => ()
            }
          None => ()
        }
        out.push(m.measure.output_type)
      }
      apply_emit(ctx, out, ag.common, path)
    }
    Sort(so) => {
      let inp_cols = validate_rel(ctx, so.input, "\{path}.input")
      if so.sorts.length() == 0 {
        ctx.err(path, "E_EMPTY_SORTS", "SortRel.sorts cannot be empty")
      }
      for i = 0; i < so.sorts.length(); i = i + 1 {
        let _ = validate_expr(
          ctx,
          so.sorts[i].expr,
          inp_cols,
          "\{path}.sorts[\{i}]",
        )
      }
      apply_emit(ctx, inp_cols, so.common, path)
    }
    Fetch(fe) => {
      let inp_cols = validate_rel(ctx, fe.input, "\{path}.input")
      validate_window_bound(ctx, fe.offset_expr, "\{path}.offset")
      validate_window_bound(ctx, fe.count_expr, "\{path}.count")
      apply_emit(ctx, inp_cols, fe.common, path)
    }
    TopN(tn) => {
      let inp_cols = validate_rel(ctx, tn.input, "\{path}.input")
      if tn.sorts.length() == 0 {
        ctx.err(path, "E_EMPTY_SORTS", "TopNRel.sorts cannot be empty")
      }
      for i = 0; i < tn.sorts.length(); i = i + 1 {
        let _ = validate_expr(
          ctx,
          tn.sorts[i].expr,
          inp_cols,
          "\{path}.sorts[\{i}]",
        )
      }
      validate_window_bound(ctx, tn.offset, "\{path}.offset")
      validate_window_bound(ctx, tn.count, "\{path}.count")
      apply_emit(ctx, inp_cols, tn.common, path)
    }
    Set(st) => {
      if st.inputs.length() < 2 {
        ctx.err(
          path,
          "E_SET_ARITY",
          "SetRel requires at least 2 inputs, got \{st.inputs.length()}",
        )
        return []
      }
      if st.op == Unspecified {
        ctx.err(path, "E_UNSPECIFIED_SET_OP", "SetRel.op cannot be UNSPECIFIED")
      }
      let first_cols = validate_rel(ctx, st.inputs[0], "\{path}.inputs[0]")
      let out = first_cols.copy()
      for i = 1; i < st.inputs.length(); i = i + 1 {
        let cols = validate_rel(ctx, st.inputs[i], "\{path}.inputs[\{i}]")
        if cols.length() != out.length() {
          ctx.err(
            "\{path}.inputs[\{i}]",
            "E_SET_COL_COUNT",
            "SetRel input[\{i}] has \{cols.length()} cols, expected \{out.length()}",
          )
        } else {
          for c = 0; c < out.length(); c = c + 1 {
            if !out[c].same_base_kind(cols[c]) {
              ctx.err(
                "\{path}.inputs[\{i}].col[\{c}]",
                "E_SET_TYPE_MISMATCH",
                "SetRel column \{c} type \{cols[c].short_name()} incompatible with \{out[c].short_name()}",
              )
            } else if cols[c].nullability() == Nullable {
              out[c] = out[c].with_nullability(Nullable)
            }
          }
        }
      }
      apply_emit(ctx, out, st.common, path)
    }
  }
}

///|
pub fn validate_plan(plan : Plan) -> ValidationResult {
  let ctx : ValidateCtx = {
    urns: Map([]),
    funcs: Map([]),
    types: Map([]),
    diags: [],
  }
  for u in plan.extension_urns {
    if ctx.urns.contains(u.extension_urn_anchor) {
      ctx.err(
        "plan.extension_urns",
        "E_DUP_URN_ANCHOR",
        "duplicate extension URN anchor #\{u.extension_urn_anchor}",
      )
    }
    ctx.urns[u.extension_urn_anchor] = u.urn
  }
  for ext in plan.extensions {
    match ext {
      ExtensionFunction(uref, anchor, name) => {
        if uref != 0U && !ctx.urns.contains(uref) {
          ctx.err(
            "plan.extensions",
            "E_UNKNOWN_URN",
            "function '\{name}' references undeclared URN anchor #\{uref}",
          )
        }
        if ctx.funcs.contains(anchor) {
          ctx.err(
            "plan.extensions",
            "E_DUP_FUNC_ANCHOR",
            "duplicate function anchor #\{anchor}",
          )
        }
        ctx.funcs[anchor] = name
      }
      ExtensionType(uref, anchor, name) => {
        if uref != 0U && !ctx.urns.contains(uref) {
          ctx.err(
            "plan.extensions",
            "E_UNKNOWN_URN",
            "type '\{name}' references undeclared URN anchor #\{uref}",
          )
        }
        ctx.types[anchor] = name
      }
      ExtensionTypeVariation(uref, _, name) =>
        if uref != 0U && !ctx.urns.contains(uref) {
          ctx.err(
            "plan.extensions",
            "E_UNKNOWN_URN",
            "type variation '\{name}' references undeclared URN anchor #\{uref}",
          )
        }
    }
  }
  if plan.relations.length() == 0 {
    ctx.err(
      "plan.relations", "E_EMPTY_PLAN", "Plan must contain at least one relation",
    )
  }
  let root_schemas : Array[Array[Type]] = []
  for i = 0; i < plan.relations.length(); i = i + 1 {
    match plan.relations[i] {
      Rel(r) => {
        let cols = validate_rel(ctx, r, "relations[\{i}].rel")
        root_schemas.push(cols)
      }
      Root(rr) => {
        let cols = validate_rel(ctx, rr.input, "relations[\{i}].root")
        let mut expected_names = 0
        for c in cols {
          expected_names = expected_names + 1 + c.dfs_name_count()
        }
        if rr.names.length() > 0 && rr.names.length() != expected_names {
          ctx.err(
            "relations[\{i}].root.names",
            "E_ROOT_NAME_COUNT",
            "RelRoot.names has \{rr.names.length()} names, output schema expects \{expected_names}",
          )
        }
        root_schemas.push(cols)
      }
    }
  }
  { diagnostics: ctx.diags, root_schemas, }
}
