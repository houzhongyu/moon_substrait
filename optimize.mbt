// Sound fixed-point Relational Algebra Logical Optimizer for Substrait Plans.
// Passes:
//   1. Constant Folding & Boolean Algebra Simplification
//   2. Filter Merging & Trivial-True Filter Elimination
//   3. Predicate Pushdown (through Sort, Project, Inner/Cross Join, and into ReadRel.filter)
//   4. CrossJoin + Filter Promotion -> Inner JoinRel
//   5. Sort + Fetch Fusion -> TopNRel
//   6. Identity Project Elimination & Consecutive Emit Composition

///|
#derive(Eq, Debug)
pub(all) struct OptimizeConfig {
  constant_folding : Bool
  filter_simplification : Bool
  predicate_pushdown : Bool
  top_n_fusion : Bool
  project_cleanup : Bool
  max_rounds : Int32
}

///|
pub fn OptimizeConfig::default() -> OptimizeConfig {
  {
    constant_folding: true,
    filter_simplification: true,
    predicate_pushdown: true,
    top_n_fusion: true,
    project_cleanup: true,
    max_rounds: 6,
  }
}

///|
#derive(Eq, Debug)
pub(all) struct OptimizeStats {
  mut constants_folded : Int32
  mut filters_eliminated : Int32
  mut filters_merged : Int32
  mut predicates_pushed : Int32
  mut cross_to_join : Int32
  mut top_n_fused : Int32
  mut projects_eliminated : Int32
  mut rounds : Int32
}

///|
fn OptimizeStats::new() -> OptimizeStats {
  {
    constants_folded: 0,
    filters_eliminated: 0,
    filters_merged: 0,
    predicates_pushed: 0,
    cross_to_join: 0,
    top_n_fused: 0,
    projects_eliminated: 0,
    rounds: 0,
  }
}

///|
#derive(Eq, Debug)
pub(all) struct OptimizeResult {
  plan : Plan
  stats : OptimizeStats
}

///|
priv struct OptCtx {
  cfg : OptimizeConfig
  stats : OptimizeStats
  funcs : Map[UInt32, String]
  mut and_anchor : UInt32?
  extra_urns : Array[SimpleExtensionURN]
  extra_exts : Array[SimpleExtensionDecl]
  mut next_urn : UInt32
  mut next_anchor : UInt32
}

///|
fn OptCtx::new(plan : Plan, cfg : OptimizeConfig) -> OptCtx {
  let funcs = plan_func_map(plan)
  let mut and_anchor : UInt32? = None
  let mut max_urn = 0U
  let mut max_anchor = 0U
  for u in plan.extension_urns {
    if u.extension_urn_anchor > max_urn {
      max_urn = u.extension_urn_anchor
    }
  }
  for ext in plan.extensions {
    match ext {
      ExtensionFunction(_, a, name) => {
        if a > max_anchor {
          max_anchor = a
        }
        if base_function_name(name) == "and" && and_anchor is None {
          and_anchor = Some(a)
        }
      }
      ExtensionType(_, a, _) | ExtensionTypeVariation(_, a, _) =>
        if a > max_anchor {
          max_anchor = a
        }
    }
  }
  {
    cfg,
    stats: OptimizeStats::new(),
    funcs,
    and_anchor,
    extra_urns: [],
    extra_exts: [],
    next_urn: max_urn + 1U,
    next_anchor: max_anchor + 1U,
  }
}

///|
fn OptCtx::fn_base(self : OptCtx, anchor : UInt32) -> String {
  match self.funcs.get(anchor) {
    Some(n) => base_function_name(n)
    None => ""
  }
}

///|
fn OptCtx::get_or_add_and_anchor(self : OptCtx) -> UInt32 {
  match self.and_anchor {
    Some(a) => a
    None => {
      let urn_id = self.next_urn
      self.next_urn += 1U
      self.extra_urns.push({ extension_urn_anchor: urn_id, urn: URN_BOOLEAN, })
      let anchor = self.next_anchor
      self.next_anchor += 1U
      self.extra_exts.push(ExtensionFunction(urn_id, anchor, "and"))
      self.funcs[anchor] = "and"
      self.and_anchor = Some(anchor)
      anchor
    }
  }
}

///|
fn OptCtx::make_and(
  self : OptCtx,
  a : Expression,
  b : Expression,
) -> Expression {
  let anchor = self.get_or_add_and_anchor()
  ScalarFunction({
    function_reference: anchor,
    arguments: [Value(a), Value(b)],
    options: [],
    output_type: t_bool(nullability=Nullable),
  })
}

///|
fn OptCtx::conjoin(self : OptCtx, exprs : Array[Expression]) -> Expression? {
  if exprs.length() == 0 {
    return None
  }
  let mut acc = exprs[0]
  for i = 1; i < exprs.length(); i = i + 1 {
    acc = self.make_and(acc, exprs[i])
  }
  Some(acc)
}

///|
fn OptCtx::split_and(
  self : OptCtx,
  expr : Expression,
  out : Array[Expression],
) -> Unit {
  match expr {
    ScalarFunction(sf) if self.fn_base(sf.function_reference) == "and" =>
      for a in sf.arguments {
        match a {
          Value(e) => self.split_and(e, out)
          _ => ()
        }
      }
    _ => out.push(expr)
  }
}

///|
fn rel_output_arity(rel : Rel) -> Int32 {
  let base = match rel {
    Read(rd) => rd.base_schema.types.length()
    Filter(fl) => rel_output_arity(fl.input)
    Project(pr) => rel_output_arity(pr.input) + pr.expressions.length()
    Join(jn) => {
      let l = rel_output_arity(jn.left)
      let r = rel_output_arity(jn.right)
      match jn.join_type {
        LeftSemi | LeftAnti => l
        RightSemi | RightAnti => r
        _ => l + r
      }
    }
    Cross(cr) => rel_output_arity(cr.left) + rel_output_arity(cr.right)
    Aggregate(ag) => {
      let g = if ag.groupings.length() == 1 {
        ag.groupings[0].expression_references.length()
      } else {
        ag.grouping_expressions.length()
      }
      g + ag.measures.length()
    }
    Sort(so) => rel_output_arity(so.input)
    Fetch(fe) => rel_output_arity(fe.input)
    TopN(tn) => rel_output_arity(tn.input)
    Set(st) =>
      if st.inputs.length() > 0 {
        rel_output_arity(st.inputs[0])
      } else {
        0
      }
  }
  match rel.common().emit_kind {
    Direct => base
    Emit(m) => m.length()
  }
}

///|
fn collect_root_refs(expr : Expression, refs : Array[Int32]) -> Bool {
  match expr {
    Literal(_) => true
    Selection(fr) =>
      match fr.root {
        RootReference =>
          match fr.segment {
            StructField(idx, _) => {
              refs.push(idx)
              true
            }
            _ => false
          }
        OuterReference(_) => false
        ExprRoot(e) => collect_root_refs(e, refs)
      }
    ScalarFunction(sf) => {
      for a in sf.arguments {
        match a {
          Value(e) => if !collect_root_refs(e, refs) { return false }
          _ => ()
        }
      }
      true
    }
    IfThen(it) => {
      for cl in it.ifs {
        if !collect_root_refs(cl.if_expr, refs) ||
          !collect_root_refs(cl.then_expr, refs) {
          return false
        }
      }
      collect_root_refs(it.else_expr, refs)
    }
    Cast(c) => collect_root_refs(c.input, refs)
    SingularOrList(sol) => {
      if !collect_root_refs(sol.value, refs) {
        return false
      }
      for o in sol.options {
        if !collect_root_refs(o, refs) {
          return false
        }
      }
      true
    }
  }
}

///|
fn remap_expr_fields(expr : Expression, f : (Int32) -> Int32) -> Expression {
  match expr {
    Literal(_) => expr
    Selection(fr) =>
      match fr.root {
        RootReference =>
          match fr.segment {
            StructField(idx, child) =>
              Selection({
                segment: StructField(f(idx), child),
                root: RootReference,
              })
            _ => expr
          }
        OuterReference(_) => expr
        ExprRoot(e) =>
          Selection({ ..fr, root: ExprRoot(remap_expr_fields(e, f)), })
      }
    ScalarFunction(sf) =>
      ScalarFunction({
        ..sf,
        arguments: sf.arguments.map(fn(a) {
          match a {
            Value(e) => Value(remap_expr_fields(e, f))
            other => other
          }
        }),
      })
    IfThen(it) =>
      IfThen({
        ifs: it.ifs.map(fn(cl) {
          {
            if_expr: remap_expr_fields(cl.if_expr, f),
            then_expr: remap_expr_fields(cl.then_expr, f),
          }
        }),
        else_expr: remap_expr_fields(it.else_expr, f),
      })
    Cast(c) => Cast({ ..c, input: remap_expr_fields(c.input, f), })
    SingularOrList(sol) =>
      SingularOrList({
        value: remap_expr_fields(sol.value, f),
        options: sol.options.map(fn(o) { remap_expr_fields(o, f) }),
      })
  }
}

///|
/// Compose outer Emit onto inner RelCommon (returns None if composition is unsafe/out-of-bounds).
fn compose_common(inner : RelCommon, outer : RelCommon) -> RelCommon {
  let emit_kind : EmitKind = match (inner.emit_kind, outer.emit_kind) {
    (Direct, Direct) => Direct
    (Direct, Emit(m)) => Emit(m)
    (Emit(m), Direct) => Emit(m)
    (Emit(m1), Emit(m2)) => {
      let composed : Array[Int32] = []
      for idx in m2 {
        if idx >= 0 && idx < m1.length() {
          composed.push(m1[idx])
        } else {
          composed.push(idx)
        }
      }
      Emit(composed)
    }
  }
  let hint = match outer.hint {
    Some(_) => outer.hint
    None => inner.hint
  }
  { emit_kind, hint, }
}

///|
fn fold_const_binary(name : String, a : Literal, b : Literal) -> Literal? {
  match (a.value, b.value) {
    (I64(x), I64(y)) =>
      match name {
        "add" => Some(Literal::new(I64(x + y)))
        "subtract" => Some(Literal::new(I64(x - y)))
        "multiply" => Some(Literal::new(I64(x * y)))
        "divide" => if y != 0L { Some(Literal::new(I64(x / y))) } else { None }
        "equal" => Some(Literal::new(Bool(x == y)))
        "not_equal" => Some(Literal::new(Bool(x != y)))
        "lt" => Some(Literal::new(Bool(x < y)))
        "lte" => Some(Literal::new(Bool(x <= y)))
        "gt" => Some(Literal::new(Bool(x > y)))
        "gte" => Some(Literal::new(Bool(x >= y)))
        _ => None
      }
    (I32(x), I32(y)) =>
      match name {
        "add" => Some(Literal::new(I32(x + y)))
        "subtract" => Some(Literal::new(I32(x - y)))
        "multiply" => Some(Literal::new(I32(x * y)))
        "divide" => if y != 0 { Some(Literal::new(I32(x / y))) } else { None }
        "equal" => Some(Literal::new(Bool(x == y)))
        "not_equal" => Some(Literal::new(Bool(x != y)))
        "lt" => Some(Literal::new(Bool(x < y)))
        "lte" => Some(Literal::new(Bool(x <= y)))
        "gt" => Some(Literal::new(Bool(x > y)))
        "gte" => Some(Literal::new(Bool(x >= y)))
        _ => None
      }
    (Fp64(x), Fp64(y)) =>
      match name {
        "add" => Some(Literal::new(Fp64(x + y)))
        "subtract" => Some(Literal::new(Fp64(x - y)))
        "multiply" => Some(Literal::new(Fp64(x * y)))
        "divide" =>
          if y != 0.0 {
            Some(Literal::new(Fp64(x / y)))
          } else {
            None
          }
        "equal" => Some(Literal::new(Bool(x == y)))
        "not_equal" => Some(Literal::new(Bool(x != y)))
        "lt" => Some(Literal::new(Bool(x < y)))
        "lte" => Some(Literal::new(Bool(x <= y)))
        "gt" => Some(Literal::new(Bool(x > y)))
        "gte" => Some(Literal::new(Bool(x >= y)))
        _ => None
      }
    (Str(x), Str(y)) =>
      match name {
        "equal" => Some(Literal::new(Bool(x == y)))
        "not_equal" => Some(Literal::new(Bool(x != y)))
        "lt" => Some(Literal::new(Bool(x < y)))
        "lte" => Some(Literal::new(Bool(x <= y)))
        "gt" => Some(Literal::new(Bool(x > y)))
        "gte" => Some(Literal::new(Bool(x >= y)))
        _ => None
      }
    (Bool(x), Bool(y)) =>
      match name {
        "equal" => Some(Literal::new(Bool(x == y)))
        "not_equal" => Some(Literal::new(Bool(x != y)))
        "and" => Some(Literal::new(Bool(x && y)))
        "or" => Some(Literal::new(Bool(x || y)))
        _ => None
      }
    _ => None
  }
}

///|
fn OptCtx::opt_expr(self : OptCtx, expr : Expression) -> Expression {
  if !self.cfg.constant_folding {
    return expr
  }
  match expr {
    Literal(_) | Selection(_) => expr
    Cast(c) => Cast({ ..c, input: self.opt_expr(c.input), })
    SingularOrList(sol) =>
      SingularOrList({
        value: self.opt_expr(sol.value),
        options: sol.options.map(fn(o) { self.opt_expr(o) }),
      })
    IfThen(it) => {
      let new_ifs : Array[IfClause] = []
      let new_else = self.opt_expr(it.else_expr)
      for cl in it.ifs {
        let cond = self.opt_expr(cl.if_expr)
        let then_e = self.opt_expr(cl.then_expr)
        match cond {
          Literal({ value: Bool(true), .. }) =>
            if new_ifs.length() == 0 {
              self.stats.constants_folded += 1
              return then_e
            } else {
              // Unreachable subsequent clauses; becomes new else
              self.stats.constants_folded += 1
              return IfThen({ ifs: new_ifs, else_expr: then_e, })
            }
          Literal({ value: Bool(false), .. }) =>
            self.stats.constants_folded += 1
          _ => new_ifs.push({ if_expr: cond, then_expr: then_e, })
        }
      }
      if new_ifs.length() == 0 {
        self.stats.constants_folded += 1
        new_else
      } else {
        IfThen({ ifs: new_ifs, else_expr: new_else, })
      }
    }
    ScalarFunction(sf) => {
      let new_args = sf.arguments.map(fn(a) {
        match a {
          Value(e) => Value(self.opt_expr(e))
          other => other
        }
      })
      let fname = self.fn_base(sf.function_reference)
      // Unary NOT simplifications
      if fname == "not" && new_args.length() == 1 {
        match new_args[0] {
          Value(Literal({ value: Bool(b), .. })) => {
            self.stats.constants_folded += 1
            return lit_bool(!b)
          }
          Value(ScalarFunction(inner)) if self.fn_base(inner.function_reference) ==
            "not" &&
            inner.arguments.length() == 1 =>
            match inner.arguments[0] {
              Value(x) => {
                self.stats.constants_folded += 1
                return x
              }
              _ => ()
            }
          _ => ()
        }
      }
      // Binary boolean algebraic identities + constant folding
      if new_args.length() == 2 {
        match (new_args[0], new_args[1]) {
          (Value(Literal(la)), Value(Literal(lb))) =>
            match fold_const_binary(fname, la, lb) {
              Some(folded) => {
                self.stats.constants_folded += 1
                return Literal(folded)
              }
              None => ()
            }
          (Value(Literal({ value: Bool(true), .. })), Value(x)) if fname ==
            "and" => {
            self.stats.constants_folded += 1
            return x
          }
          (Value(x), Value(Literal({ value: Bool(true), .. }))) if fname ==
            "and" => {
            self.stats.constants_folded += 1
            return x
          }
          (Value(Literal({ value: Bool(false), .. })), _) if fname == "and" => {
            self.stats.constants_folded += 1
            return lit_bool(false)
          }
          (_, Value(Literal({ value: Bool(false), .. }))) if fname == "and" => {
            self.stats.constants_folded += 1
            return lit_bool(false)
          }
          (Value(Literal({ value: Bool(false), .. })), Value(x)) if fname ==
            "or" => {
            self.stats.constants_folded += 1
            return x
          }
          (Value(x), Value(Literal({ value: Bool(false), .. }))) if fname ==
            "or" => {
            self.stats.constants_folded += 1
            return x
          }
          (Value(Literal({ value: Bool(true), .. })), _) if fname == "or" => {
            self.stats.constants_folded += 1
            return lit_bool(true)
          }
          (_, Value(Literal({ value: Bool(true), .. }))) if fname == "or" => {
            self.stats.constants_folded += 1
            return lit_bool(true)
          }
          _ => ()
        }
      }
      ScalarFunction({ ..sf, arguments: new_args, })
    }
  }
}

///|
fn OptCtx::opt_rel(self : OptCtx, rel : Rel) -> Rel {
  match rel {
    Read(rd) =>
      Read({ ..rd, filter: rd.filter.map(fn(f) { self.opt_expr(f) }), })
    Filter(fl) => {
      let inp = self.opt_rel(fl.input)
      let cond = self.opt_expr(fl.condition)
      if self.cfg.filter_simplification {
        // Filter(true, x) -> x
        match cond {
          Literal({ value: Bool(true), .. }) => {
            self.stats.filters_eliminated += 1
            return inp.with_common(compose_common(inp.common(), fl.common))
          }
          _ => ()
        }
        // Filter(p1, Filter(p2, x)) -> Filter(p2 AND p1, x)
        match inp {
          Filter(inner) if inner.common.emit_kind == Direct => {
            self.stats.filters_merged += 1
            let merged = self.opt_expr(self.make_and(inner.condition, cond))
            return self.opt_rel(
              Filter({
                common: fl.common,
                input: inner.input,
                condition: merged,
              }),
            )
          }
          _ => ()
        }
      }
      if self.cfg.predicate_pushdown {
        // Push Filter into ReadRel.filter (when Read has Direct emit)
        match inp {
          Read(rd) if rd.common.emit_kind == Direct => {
            self.stats.predicates_pushed += 1
            let new_f = match rd.filter {
              Some(existing) => self.opt_expr(self.make_and(existing, cond))
              None => cond
            }
            return Read({ ..rd, common: fl.common, filter: Some(new_f), })
          }
          // Push Filter below SortRel (when Sort has Direct emit)
          Sort(so) if so.common.emit_kind == Direct => {
            self.stats.predicates_pushed += 1
            let pushed = self.opt_rel(
              Filter({
                common: RelCommon::direct(),
                input: so.input,
                condition: cond,
              }),
            )
            return Sort({ ..so, common: fl.common, input: pushed, })
          }
          // Push Filter below ProjectRel when all referenced columns come directly from input
          Project(pr) => {
            let inp_arity = rel_output_arity(pr.input)
            let refs : Array[Int32] = []
            if collect_root_refs(cond, refs) {
              match pr.common.emit_kind {
                Direct => {
                  let mut all_in_input = true
                  for r in refs {
                    if r < 0 || r >= inp_arity {
                      all_in_input = false
                    }
                  }
                  if all_in_input {
                    self.stats.predicates_pushed += 1
                    let pushed = self.opt_rel(
                      Filter({
                        common: RelCommon::direct(),
                        input: pr.input,
                        condition: cond,
                      }),
                    )
                    return Project({ ..pr, common: fl.common, input: pushed, })
                  }
                }
                Emit(m) => {
                  let mut all_in_input = true
                  for r in refs {
                    if r < 0 || r >= m.length() || m[r] < 0 || m[r] >= inp_arity {
                      all_in_input = false
                    }
                  }
                  if all_in_input {
                    self.stats.predicates_pushed += 1
                    let remapped = remap_expr_fields(cond, fn(i) { m[i] })
                    let pushed = self.opt_rel(
                      Filter({
                        common: RelCommon::direct(),
                        input: pr.input,
                        condition: remapped,
                      }),
                    )
                    return Project({
                      ..pr,
                      common: compose_common(pr.common, fl.common),
                      input: pushed,
                    })
                  }
                }
              }
            }
          }
          // Split & push conjunctive predicates below Inner JoinRel
          Join(jn) if jn.join_type == Inner && jn.common.emit_kind == Direct => {
            let left_arity = rel_output_arity(jn.left)
            let conjuncts : Array[Expression] = []
            self.split_and(cond, conjuncts)
            let left_preds : Array[Expression] = []
            let right_preds : Array[Expression] = []
            let stay_preds : Array[Expression] = []
            for c in conjuncts {
              let refs : Array[Int32] = []
              if collect_root_refs(c, refs) && refs.length() > 0 {
                let mut all_l = true
                let mut all_r = true
                for r in refs {
                  if r >= left_arity {
                    all_l = false
                  }
                  if r < left_arity {
                    all_r = false
                  }
                }
                if all_l {
                  left_preds.push(c)
                } else if all_r {
                  right_preds.push(
                    remap_expr_fields(c, fn(i) { i - left_arity }),
                  )
                } else {
                  stay_preds.push(c)
                }
              } else {
                stay_preds.push(c)
              }
            }
            if left_preds.length() > 0 || right_preds.length() > 0 {
              self.stats.predicates_pushed += left_preds.length() +
                right_preds.length()
              let new_left = match self.conjoin(left_preds) {
                Some(lp) =>
                  self.opt_rel(
                    Filter({
                      common: RelCommon::direct(),
                      input: jn.left,
                      condition: lp,
                    }),
                  )
                None => jn.left
              }
              let new_right = match self.conjoin(right_preds) {
                Some(rp) =>
                  self.opt_rel(
                    Filter({
                      common: RelCommon::direct(),
                      input: jn.right,
                      condition: rp,
                    }),
                  )
                None => jn.right
              }
              match self.conjoin(stay_preds) {
                Some(rem) =>
                  return Filter({
                    common: fl.common,
                    input: Join({ ..jn, left: new_left, right: new_right, }),
                    condition: rem,
                  })
                None =>
                  return Join({
                    ..jn,
                    common: fl.common,
                    left: new_left,
                    right: new_right,
                  })
              }
            }
          }
          // Promote Filter over CrossRel -> push single-side preds & turn cross preds into Inner Join
          Cross(cr) if cr.common.emit_kind == Direct => {
            let left_arity = rel_output_arity(cr.left)
            let conjuncts : Array[Expression] = []
            self.split_and(cond, conjuncts)
            let left_preds : Array[Expression] = []
            let right_preds : Array[Expression] = []
            let join_preds : Array[Expression] = []
            for c in conjuncts {
              let refs : Array[Int32] = []
              if collect_root_refs(c, refs) && refs.length() > 0 {
                let mut all_l = true
                let mut all_r = true
                for r in refs {
                  if r >= left_arity {
                    all_l = false
                  }
                  if r < left_arity {
                    all_r = false
                  }
                }
                if all_l {
                  left_preds.push(c)
                } else if all_r {
                  right_preds.push(
                    remap_expr_fields(c, fn(i) { i - left_arity }),
                  )
                } else {
                  join_preds.push(c)
                }
              } else {
                join_preds.push(c)
              }
            }
            self.stats.predicates_pushed += left_preds.length() +
              right_preds.length()
            let new_left = match self.conjoin(left_preds) {
              Some(lp) =>
                self.opt_rel(
                  Filter({
                    common: RelCommon::direct(),
                    input: cr.left,
                    condition: lp,
                  }),
                )
              None => cr.left
            }
            let new_right = match self.conjoin(right_preds) {
              Some(rp) =>
                self.opt_rel(
                  Filter({
                    common: RelCommon::direct(),
                    input: cr.right,
                    condition: rp,
                  }),
                )
              None => cr.right
            }
            match self.conjoin(join_preds) {
              Some(jp) => {
                self.stats.cross_to_join += 1
                return Join({
                  common: fl.common,
                  left: new_left,
                  right: new_right,
                  expression: Some(jp),
                  post_join_filter: None,
                  join_type: Inner,
                })
              }
              None =>
                return Cross({
                  common: fl.common,
                  left: new_left,
                  right: new_right,
                })
            }
          }
          _ => ()
        }
      }
      Filter({ common: fl.common, input: inp, condition: cond, })
    }
    Project(pr) => {
      let inp = self.opt_rel(pr.input)
      let exprs = pr.expressions.map(fn(e) { self.opt_expr(e) })
      if self.cfg.project_cleanup && exprs.length() == 0 {
        self.stats.projects_eliminated += 1
        return inp.with_common(compose_common(inp.common(), pr.common))
      }
      Project({ common: pr.common, input: inp, expressions: exprs, })
    }
    Join(jn) => {
      let left = self.opt_rel(jn.left)
      let right = self.opt_rel(jn.right)
      let expr = jn.expression.map(fn(e) { self.opt_expr(e) })
      let post = jn.post_join_filter.map(fn(e) { self.opt_expr(e) })
      Join({ ..jn, left, right, expression: expr, post_join_filter: post, })
    }
    Cross(cr) =>
      Cross({
        common: cr.common,
        left: self.opt_rel(cr.left),
        right: self.opt_rel(cr.right),
      })
    Aggregate(ag) =>
      Aggregate({
        common: ag.common,
        input: self.opt_rel(ag.input),
        groupings: ag.groupings,
        measures: ag.measures.map(fn(m) {
          {
            measure: {
              ..m.measure,
              arguments: m.measure.arguments.map(fn(a) {
                match a {
                  Value(e) => Value(self.opt_expr(e))
                  other => other
                }
              }),
            },
            filter: m.filter.map(fn(f) { self.opt_expr(f) }),
          }
        }),
        grouping_expressions: ag.grouping_expressions.map(fn(e) {
          self.opt_expr(e)
        }),
      })
    Sort(so) =>
      Sort({
        common: so.common,
        input: self.opt_rel(so.input),
        sorts: so.sorts.map(fn(s) { { ..s, expr: self.opt_expr(s.expr), } }),
      })
    Fetch(fe) => {
      let inp = self.opt_rel(fe.input)
      let off = fe.offset_expr.map(fn(e) { self.opt_expr(e) })
      let cnt = fe.count_expr.map(fn(e) { self.opt_expr(e) })
      if self.cfg.top_n_fusion {
        match inp {
          Sort(so) if so.common.emit_kind == Direct => {
            self.stats.top_n_fused += 1
            return TopN({
              common: fe.common,
              input: so.input,
              sorts: so.sorts,
              offset: off,
              count: cnt,
              mode: RowsOnly,
            })
          }
          _ => ()
        }
      }
      Fetch({
        common: fe.common,
        input: inp,
        offset_expr: off,
        count_expr: cnt,
      })
    }
    TopN(tn) =>
      TopN({
        ..tn,
        input: self.opt_rel(tn.input),
        sorts: tn.sorts.map(fn(s) { { ..s, expr: self.opt_expr(s.expr), } }),
        offset: tn.offset.map(fn(e) { self.opt_expr(e) }),
        count: tn.count.map(fn(e) { self.opt_expr(e) }),
      })
    Set(st) => Set({ ..st, inputs: st.inputs.map(fn(r) { self.opt_rel(r) }), })
  }
}

///|
pub fn optimize_plan(
  plan : Plan,
  config~ : OptimizeConfig = OptimizeConfig::default(),
) -> OptimizeResult {
  let ctx = OptCtx::new(plan, config)
  let mut cur_rels = plan.relations
  for round = 0; round < config.max_rounds; round = round + 1 {
    ctx.stats.rounds = round + 1
    let next_rels = cur_rels.map(fn(pr) {
      match pr {
        Rel(r) => PlanRel::Rel(ctx.opt_rel(r))
        Root(rr) => PlanRel::Root({ ..rr, input: ctx.opt_rel(rr.input), })
      }
    })
    if next_rels == cur_rels {
      break
    }
    cur_rels = next_rels
  }
  let urns = plan.extension_urns.copy()
  for u in ctx.extra_urns {
    urns.push(u)
  }
  let exts = plan.extensions.copy()
  for e in ctx.extra_exts {
    exts.push(e)
  }
  {
    plan: {
      ..plan,
      extension_urns: urns,
      extensions: exts,
      relations: cur_rels,
    },
    stats: ctx.stats,
  }
}
