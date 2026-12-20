// Reference in-memory relational evaluator for Substrait Plans.
// Supports SQL three-valued NULL semantics, joins, aggregates, sorting, TopN,
// set operations, and Substrait append + Emit column projection semantics.

///|
#derive(Eq, Debug)
pub suberror EvalError {
  TableNotFound(String)
  FieldOutOfRange(Int32, Int32)
  UnsupportedOperator(String)
  UnsupportedFunction(String)
  TypeError(String)
  DivisionByZero
  EmptyPlan
}

///|
#derive(Eq, Debug)
pub(all) enum Value {
  VNull
  VBool(Bool)
  VInt(Int64)
  VFloat(Double)
  VStr(String)
  VBytes(Bytes)
}

///|
pub fn Value::display(self : Value) -> String {
  match self {
    VNull => "NULL"
    VBool(b) => if b { "true" } else { "false" }
    VInt(v) => v.to_string()
    VFloat(v) => v.to_string()
    VStr(s) => s
    VBytes(b) => "x'\{bytes_to_hex(b)}'"
  }
}

///|
fn Value::key_repr(self : Value) -> String {
  match self {
    VNull => "N"
    VBool(b) => if b { "B1" } else { "B0" }
    VInt(v) => "I\{v}"
    VFloat(v) => "F\{v.reinterpret_as_uint64()}"
    VStr(s) => "S\{s.length()}:\{s}"
    VBytes(b) => "X\{bytes_to_hex(b)}"
  }
}

///|
fn row_key(row : Array[Value]) -> String {
  row.map(Value::key_repr).join("|")
}

///|
fn value_cmp(a : Value, b : Value) -> Int32 {
  match (a, b) {
    (VNull, VNull) => 0
    (VNull, _) => -1
    (_, VNull) => 1
    (VBool(x), VBool(y)) => if x == y { 0 } else if x { 1 } else { -1 }
    (VInt(x), VInt(y)) => x.compare(y)
    (VFloat(x), VFloat(y)) => x.compare(y)
    (VInt(x), VFloat(y)) => x.to_double().compare(y)
    (VFloat(x), VInt(y)) => x.compare(y.to_double())
    (VStr(x), VStr(y)) => x.compare(y)
    (VBytes(x), VBytes(y)) => bytes_to_hex(x).compare(bytes_to_hex(y))
    _ => a.key_repr().compare(b.key_repr())
  }
}

///|
#derive(Eq, Debug)
pub(all) struct Table {
  names : Array[String]
  rows : Array[Array[Value]]
}

///|
pub fn Table::new(names : Array[String], rows : Array[Array[Value]]) -> Table {
  { names, rows, }
}

///|
pub fn Table::pretty_print(self : Table) -> String {
  let ncols = if self.names.length() > 0 {
    self.names.length()
  } else if self.rows.length() > 0 {
    self.rows[0].length()
  } else {
    0
  }
  if ncols == 0 {
    return "(empty table)\n"
  }
  let widths : Array[Int32] = Array::make(ncols, 0)
  for c = 0; c < ncols; c = c + 1 {
    let hdr = if c < self.names.length() { self.names[c] } else { "col\{c}" }
    widths[c] = hdr.length()
  }
  for row in self.rows {
    for c = 0; c < ncols && c < row.length(); c = c + 1 {
      let l = row[c].display().length()
      if l > widths[c] {
        widths[c] = l
      }
    }
  }
  let sb = StringBuilder(capacity=256)
  fn pad(s : String, w : Int32) -> String {
    let out = StringBuilder(capacity=w)
    out.write_string(s)
    for k = s.length(); k < w; k = k + 1 {
      out.write_char(' ')
    }
    out.to_string()
  }
  // Header
  sb.write_string("|")
  for c = 0; c < ncols; c = c + 1 {
    let hdr = if c < self.names.length() { self.names[c] } else { "col\{c}" }
    sb.write_string(" \{pad(hdr, widths[c])} |")
  }
  sb.write_string("\n|")
  for c = 0; c < ncols; c = c + 1 {
    for k = 0; k < widths[c] + 2; k = k + 1 {
      sb.write_char('-')
    }
    sb.write_string("|")
  }
  sb.write_string("\n")
  for row in self.rows {
    sb.write_string("|")
    for c = 0; c < ncols; c = c + 1 {
      let v = if c < row.length() { row[c].display() } else { "NULL" }
      sb.write_string(" \{pad(v, widths[c])} |")
    }
    sb.write_string("\n")
  }
  sb.to_string()
}

///|
pub struct Database {
  tables : Map[String, Table]
}

///|
pub fn Database::new() -> Database {
  { tables: Map([]), }
}

///|
pub fn Database::register(
  self : Database,
  name : String,
  table : Table,
) -> Unit {
  self.tables[name] = table
}

///|
priv struct EvalCtx {
  db : Database
  funcs : Map[UInt32, String]
}

///|
fn EvalCtx::fn_base(self : EvalCtx, anchor : UInt32) -> String {
  match self.funcs.get(anchor) {
    Some(n) => base_function_name(n)
    None => ""
  }
}

///|
fn eval_literal(lit : Literal) -> Value {
  match lit.value {
    Bool(b) => VBool(b)
    I8(v) | I16(v) | I32(v) | Date(v) => VInt(v.to_int64())
    I64(v) | Timestamp(_, v) | TimestampTz(_, v) => VInt(v)
    Fp32(v) => VFloat(v.to_double())
    Fp64(v) => VFloat(v)
    Str(s) => VStr(s)
    Binary(b) => VBytes(b)
    Null(_) => VNull
    _ => VNull
  }
}

///|
fn eval_scalar_fn(name : String, args : Array[Value]) -> Value raise EvalError {
  // Three-valued boolean logic handles NULL specially
  if name == "and" && args.length() == 2 {
    return match (args[0], args[1]) {
      (VBool(false), _) | (_, VBool(false)) => VBool(false)
      (VBool(true), VBool(true)) => VBool(true)
      _ => VNull
    }
  }
  if name == "or" && args.length() == 2 {
    return match (args[0], args[1]) {
      (VBool(true), _) | (_, VBool(true)) => VBool(true)
      (VBool(false), VBool(false)) => VBool(false)
      _ => VNull
    }
  }
  if name == "not" && args.length() == 1 {
    return match args[0] {
      VBool(b) => VBool(!b)
      VNull => VNull
      _ => raise TypeError("not expects bool")
    }
  }
  if name == "is_null" && args.length() == 1 {
    return VBool(args[0] == VNull)
  }
  if name == "is_not_null" && args.length() == 1 {
    return VBool(args[0] != VNull)
  }
  // All remaining strict scalar functions propagate NULL
  for a in args {
    if a == VNull {
      return VNull
    }
  }
  if args.length() == 2 {
    let (a, b) = (args[0], args[1])
    match name {
      "equal" => return VBool(value_cmp(a, b) == 0)
      "not_equal" => return VBool(value_cmp(a, b) != 0)
      "lt" => return VBool(value_cmp(a, b) < 0)
      "lte" => return VBool(value_cmp(a, b) <= 0)
      "gt" => return VBool(value_cmp(a, b) > 0)
      "gte" => return VBool(value_cmp(a, b) >= 0)
      "add" =>
        return match (a, b) {
          (VInt(x), VInt(y)) => VInt(x + y)
          (VFloat(x), VFloat(y)) => VFloat(x + y)
          (VInt(x), VFloat(y)) => VFloat(x.to_double() + y)
          (VFloat(x), VInt(y)) => VFloat(x + y.to_double())
          _ => raise TypeError("add expects numeric args")
        }
      "subtract" =>
        return match (a, b) {
          (VInt(x), VInt(y)) => VInt(x - y)
          (VFloat(x), VFloat(y)) => VFloat(x - y)
          (VInt(x), VFloat(y)) => VFloat(x.to_double() - y)
          (VFloat(x), VInt(y)) => VFloat(x - y.to_double())
          _ => raise TypeError("subtract expects numeric args")
        }
      "multiply" =>
        return match (a, b) {
          (VInt(x), VInt(y)) => VInt(x * y)
          (VFloat(x), VFloat(y)) => VFloat(x * y)
          (VInt(x), VFloat(y)) => VFloat(x.to_double() * y)
          (VFloat(x), VInt(y)) => VFloat(x * y.to_double())
          _ => raise TypeError("multiply expects numeric args")
        }
      "divide" =>
        return match (a, b) {
          (VInt(x), VInt(y)) =>
            if y == 0L {
              raise DivisionByZero
            } else {
              VInt(x / y)
            }
          (VFloat(x), VFloat(y)) =>
            if y == 0.0 {
              raise DivisionByZero
            } else {
              VFloat(x / y)
            }
          (VInt(x), VFloat(y)) =>
            if y == 0.0 {
              raise DivisionByZero
            } else {
              VFloat(x.to_double() / y)
            }
          (VFloat(x), VInt(y)) =>
            if y == 0L {
              raise DivisionByZero
            } else {
              VFloat(x / y.to_double())
            }
          _ => raise TypeError("divide expects numeric args")
        }
      "concat" =>
        return match (a, b) {
          (VStr(x), VStr(y)) => VStr(x + y)
          _ => raise TypeError("concat expects string args")
        }
      _ => ()
    }
  }
  if args.length() == 1 {
    match (name, args[0]) {
      ("char_length", VStr(s)) => return VInt(s.length().to_int64())
      ("abs", VInt(x)) => return VInt(if x < 0L { -x } else { x })
      ("abs", VFloat(x)) => return VFloat(if x < 0.0 { -x } else { x })
      ("negate", VInt(x)) => return VInt(-x)
      ("negate", VFloat(x)) => return VFloat(-x)
      _ => ()
    }
  }
  raise UnsupportedFunction(name)
}

///|
fn EvalCtx::eval_expr(
  self : EvalCtx,
  expr : Expression,
  row : Array[Value],
) -> Value raise EvalError {
  match expr {
    Literal(l) => eval_literal(l)
    Selection(fr) =>
      match fr.segment {
        StructField(idx, None) =>
          if idx < 0 || idx >= row.length() {
            raise FieldOutOfRange(idx, row.length())
          } else {
            row[idx]
          }
        _ => raise UnsupportedOperator("nested reference segment")
      }
    ScalarFunction(sf) => {
      let name = self.fn_base(sf.function_reference)
      let vals : Array[Value] = []
      for a in sf.arguments {
        match a {
          Value(e) => vals.push(self.eval_expr(e, row))
          _ => ()
        }
      }
      eval_scalar_fn(name, vals)
    }
    IfThen(it) => {
      for cl in it.ifs {
        match self.eval_expr(cl.if_expr, row) {
          VBool(true) => return self.eval_expr(cl.then_expr, row)
          _ => ()
        }
      }
      self.eval_expr(it.else_expr, row)
    }
    Cast(c) => {
      let v = self.eval_expr(c.input, row)
      if v == VNull {
        return VNull
      }
      match (c.target_type, v) {
        (Fp64(_), VInt(x)) | (Fp32(_), VInt(x)) => VFloat(x.to_double())
        (I64(_), VFloat(x)) | (I32(_), VFloat(x)) => VInt(x.to_int64())
        (Str(_), other) => VStr(other.display())
        (Bool(_), VInt(x)) => VBool(x != 0L)
        _ => v
      }
    }
    SingularOrList(sol) => {
      let target = self.eval_expr(sol.value, row)
      if target == VNull {
        return VNull
      }
      let mut saw_null = false
      for o in sol.options {
        let ov = self.eval_expr(o, row)
        if ov == VNull {
          saw_null = true
        } else if value_cmp(target, ov) == 0 {
          return VBool(true)
        }
      }
      if saw_null {
        VNull
      } else {
        VBool(false)
      }
    }
  }
}

///|
fn EvalCtx::eval_bool(
  self : EvalCtx,
  expr : Expression,
  row : Array[Value],
) -> Bool raise EvalError {
  match self.eval_expr(expr, row) {
    VBool(true) => true
    _ => false
  }
}

///|
fn apply_emit_rows(
  rows : Array[Array[Value]],
  common : RelCommon,
) -> Array[Array[Value]] raise EvalError {
  match common.emit_kind {
    Direct => rows
    Emit(mapping) => {
      let out : Array[Array[Value]] = []
      for row in rows {
        let proj : Array[Value] = []
        for idx in mapping {
          if idx < 0 || idx >= row.length() {
            raise FieldOutOfRange(idx, row.length())
          }
          proj.push(row[idx])
        }
        out.push(proj)
      }
      out
    }
  }
}

///|
fn compare_sort_keys(
  sorts : Array[SortField],
  a : Array[Value],
  b : Array[Value],
) -> Int32 {
  for i, sf in sorts {
    let va = a[i]
    let vb = b[i]
    if va == VNull && vb == VNull {
      continue
    }
    match sf.direction {
      AscNullsFirst => {
        if va == VNull {
          return -1
        }
        if vb == VNull {
          return 1
        }
        let c = value_cmp(va, vb)
        if c != 0 {
          return c
        }
      }
      AscNullsLast | Clustered | Unspecified => {
        if va == VNull {
          return 1
        }
        if vb == VNull {
          return -1
        }
        let c = value_cmp(va, vb)
        if c != 0 {
          return c
        }
      }
      DescNullsFirst => {
        if va == VNull {
          return -1
        }
        if vb == VNull {
          return 1
        }
        let c = value_cmp(vb, va)
        if c != 0 {
          return c
        }
      }
      DescNullsLast => {
        if va == VNull {
          return 1
        }
        if vb == VNull {
          return -1
        }
        let c = value_cmp(vb, va)
        if c != 0 {
          return c
        }
      }
    }
  }
  0
}

///|
priv struct KeyedRow {
  keys : Array[Value]
  row : Array[Value]
}

///|
/// Evaluate fallible expressions once per row before the stable sort.
/// Keep the materialized keys for TopN WITH TIES as well.
fn sort_rows(
  ctx : EvalCtx,
  sorts : Array[SortField],
  rows : Array[Array[Value]],
) -> Array[KeyedRow] raise EvalError {
  let keyed : Array[KeyedRow] = []
  for row in rows {
    let keys : Array[Value] = []
    for field in sorts {
      keys.push(ctx.eval_expr(field.expr, row))
    }
    keyed.push({ keys, row, })
  }
  keyed
  .mut_view()
  .stable_sort_by(fn(a, b) { compare_sort_keys(sorts, a.keys, b.keys) })
  keyed
}

///|
fn eval_measure(
  ctx : EvalCtx,
  m : Measure,
  group_rows : Array[Array[Value]],
) -> Value raise EvalError {
  let fname = ctx.fn_base(m.measure.function_reference)
  let vals : Array[Value] = []
  let seen : Map[String, Bool] = Map([])
  for row in group_rows {
    match m.filter {
      Some(f) => if !ctx.eval_bool(f, row) { continue }
      None => ()
    }
    if m.measure.arguments.length() == 0 {
      vals.push(VInt(1L))
    } else {
      match m.measure.arguments[0] {
        Value(e) => {
          let v = ctx.eval_expr(e, row)
          if v != VNull {
            if m.measure.invocation == Distinct {
              let k = v.key_repr()
              if !seen.contains(k) {
                seen[k] = true
                vals.push(v)
              }
            } else {
              vals.push(v)
            }
          }
        }
        _ => ()
      }
    }
  }
  match fname {
    "count" => VInt(vals.length().to_int64())
    "sum" => {
      if vals.length() == 0 {
        return VNull
      }
      let mut is_float = match m.measure.output_type {
        Fp32(_) | Fp64(_) => true
        _ => false
      }
      for v in vals {
        if v is VFloat(_) {
          is_float = true
        }
      }
      if is_float {
        let mut s = 0.0
        for v in vals {
          match v {
            VFloat(x) => s += x
            VInt(x) => s += x.to_double()
            _ => raise TypeError("sum expects numeric")
          }
        }
        VFloat(s)
      } else {
        let mut s = 0L
        for v in vals {
          match v {
            VInt(x) => s += x
            _ => raise TypeError("sum expects int")
          }
        }
        VInt(s)
      }
    }
    "avg" => {
      if vals.length() == 0 {
        return VNull
      }
      let mut s = 0.0
      for v in vals {
        match v {
          VFloat(x) => s += x
          VInt(x) => s += x.to_double()
          _ => raise TypeError("avg expects numeric")
        }
      }
      VFloat(s / vals.length().to_double())
    }
    "min" => {
      if vals.length() == 0 {
        return VNull
      }
      let mut best = vals[0]
      for i = 1; i < vals.length(); i = i + 1 {
        if value_cmp(vals[i], best) < 0 {
          best = vals[i]
        }
      }
      best
    }
    "max" => {
      if vals.length() == 0 {
        return VNull
      }
      let mut best = vals[0]
      for i = 1; i < vals.length(); i = i + 1 {
        if value_cmp(vals[i], best) > 0 {
          best = vals[i]
        }
      }
      best
    }
    _ => raise UnsupportedFunction("aggregate: \{fname}")
  }
}

///|
/// Evaluate the window once, without a row. Clamp each bound while it
/// is still Int64 so neither narrowing nor start + count can overflow.
fn EvalCtx::window_bounds(
  self : EvalCtx,
  offset : Expression?,
  count : Expression?,
  size : Int32,
) -> (Int32, Int32) raise EvalError {
  fn bound(
    e : Expression?,
    default_value : Int32,
    cap : Int32,
  ) -> Int32 raise EvalError {
    match e {
      None => default_value
      Some(expr) =>
        match self.eval_expr(expr, []) {
          VNull => default_value
          VInt(n) if n >= 0L =>
            if n >= cap.to_int64() {
              cap
            } else {
              n.to_int()
            }
          _ =>
            raise TypeError(
              "offset and count must be non-negative integers or null",
            )
        }
    }
  }
  let start = bound(offset, 0, size)
  let remaining = size - start
  (start, start + bound(count, remaining, remaining))
}

///|
/// Count matches per secondary input. Folding a distinct intersection
/// pairwise would lose both "any input" matches and duplicate counts.
fn EvalCtx::eval_set_rows(
  self : EvalCtx,
  st : SetRel,
  first : Array[Array[Value]],
) -> Array[Array[Value]] raise EvalError {
  let out : Array[Array[Value]] = []
  let seen : Map[String, Bool] = Map([])
  if st.op == UnionAll || st.op == UnionDistinct {
    for i = 0; i < st.inputs.length(); i = i + 1 {
      let rows = if i == 0 { first } else { self.eval_rel(st.inputs[i]).0 }
      for row in rows {
        if st.op == UnionAll {
          out.push(row)
        } else {
          let key = row_key(row)
          if !seen.contains(key) {
            seen[key] = true
            out.push(row)
          }
        }
      }
    }
    return out
  }
  if st.op == Unspecified {
    raise UnsupportedOperator("SetOp::Unspecified")
  }
  // Per key: number of inputs containing it, sum and smallest positive count.
  let stats : Map[String, (Int32, Int64, Int32)] = Map([])
  for i = 1; i < st.inputs.length(); i = i + 1 {
    let (rhs, _) = self.eval_rel(st.inputs[i])
    let freq : Map[String, Int32] = Map([])
    for row in rhs {
      let key = row_key(row)
      freq[key] = freq.get_or_default(key, 0) + 1
    }
    for key, n in freq {
      let (hits, total, smallest) = stats.get_or_default(key, (0, 0L, n))
      stats[key] = (
        hits + 1,
        total + n.to_int64(),
        if n < smallest {
          n
        } else {
          smallest
        },
      )
    }
  }
  let copies : Map[String, Int32] = Map([])
  for row in first {
    let key = row_key(row)
    let (hits, total, smallest) = stats.get_or_default(key, (0, 0L, 0))
    let all_match = hits == st.inputs.length() - 1
    let ordinal = copies.get_or_default(key, 0) + 1
    copies[key] = ordinal
    let keep = match st.op {
      IntersectionPrimary => ordinal == 1 && hits > 0
      IntersectionMultiset => ordinal == 1 && all_match
      IntersectionMultisetAll => all_match && ordinal <= smallest
      MinusPrimary => ordinal == 1 && hits == 0
      MinusPrimaryAll => ordinal.to_int64() > total
      MinusMultiset => !all_match
      _ => raise UnsupportedOperator("unsupported set operation")
    }
    if keep {
      out.push(row)
    }
  }
  out
}

///|
fn EvalCtx::eval_rel(
  self : EvalCtx,
  rel : Rel,
) -> (Array[Array[Value]], Int32) raise EvalError {
  match rel {
    Read(rd) => {
      let raw_rows : Array[Array[Value]] = match rd.read_type {
        NamedTable(ns) => {
          let full_name = ns.join(".")
          let tbl = match self.db.tables.get(full_name) {
            Some(t) => t
            None =>
              if ns.length() > 0 {
                match self.db.tables.get(ns[ns.length() - 1]) {
                  Some(t) => t
                  None => raise TableNotFound(full_name)
                }
              } else {
                raise TableNotFound(full_name)
              }
          }
          tbl.rows.copy()
        }
        VirtualTable(vrows) => {
          let out : Array[Array[Value]] = []
          for vr in vrows {
            let r : Array[Value] = []
            for e in vr {
              r.push(self.eval_expr(e, []))
            }
            out.push(r)
          }
          out
        }
        LocalFiles(_) => raise UnsupportedOperator("LocalFiles runtime I/O")
      }
      let filtered = match rd.filter {
        Some(f) => {
          let kept : Array[Array[Value]] = []
          for r in raw_rows {
            if self.eval_bool(f, r) {
              kept.push(r)
            }
          }
          kept
        }
        None => raw_rows
      }
      let arity = match rd.common.emit_kind {
        Direct => rd.base_schema.types.length()
        Emit(m) => m.length()
      }
      (apply_emit_rows(filtered, rd.common), arity)
    }
    Filter(fl) => {
      let (rows, arity) = self.eval_rel(fl.input)
      let kept : Array[Array[Value]] = []
      for r in rows {
        if self.eval_bool(fl.condition, r) {
          kept.push(r)
        }
      }
      let out_arity = match fl.common.emit_kind {
        Direct => arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(kept, fl.common), out_arity)
    }
    Project(pr) => {
      let (rows, inp_arity) = self.eval_rel(pr.input)
      let appended : Array[Array[Value]] = []
      for r in rows {
        let nr = r.copy()
        for e in pr.expressions {
          nr.push(self.eval_expr(e, r))
        }
        appended.push(nr)
      }
      let out_arity = match pr.common.emit_kind {
        Direct => inp_arity + pr.expressions.length()
        Emit(m) => m.length()
      }
      (apply_emit_rows(appended, pr.common), out_arity)
    }
    Cross(cr) => {
      let (lrows, larity) = self.eval_rel(cr.left)
      let (rrows, rarity) = self.eval_rel(cr.right)
      let prod : Array[Array[Value]] = []
      for lr in lrows {
        for rr in rrows {
          let row = lr.copy()
          for v in rr {
            row.push(v)
          }
          prod.push(row)
        }
      }
      let out_arity = match cr.common.emit_kind {
        Direct => larity + rarity
        Emit(m) => m.length()
      }
      (apply_emit_rows(prod, cr.common), out_arity)
    }
    Join(jn) => {
      let (lrows, larity) = self.eval_rel(jn.left)
      let (rrows, rarity) = self.eval_rel(jn.right)
      let null_left = Array::make(larity, Value::VNull)
      let null_right = Array::make(rarity, Value::VNull)
      let right_matched = Array::make(rrows.length(), false)
      let out : Array[Array[Value]] = []
      for lr in lrows {
        let mut l_matched = false
        for ri = 0; ri < rrows.length(); ri = ri + 1 {
          let rr = rrows[ri]
          let combined = lr.copy()
          for v in rr {
            combined.push(v)
          }
          let ok = match jn.expression {
            Some(e) => self.eval_bool(e, combined)
            None => true
          }
          if ok {
            l_matched = true
            right_matched[ri] = true
            match jn.join_type {
              Inner | Left | Right | Outer | LeftSingle | RightSingle =>
                out.push(combined)
              LeftSemi => {
                out.push(lr.copy())
                break
              }
              LeftAnti | RightSemi | RightAnti | Unspecified => ()
            }
          }
        }
        if !l_matched {
          match jn.join_type {
            Left | Outer | LeftSingle => {
              let combined = lr.copy()
              for v in null_right {
                combined.push(v)
              }
              out.push(combined)
            }
            LeftAnti => out.push(lr.copy())
            _ => ()
          }
        }
      }
      match jn.join_type {
        Right | Outer | RightSingle =>
          for ri = 0; ri < rrows.length(); ri = ri + 1 {
            if !right_matched[ri] {
              let combined = null_left.copy()
              for v in rrows[ri] {
                combined.push(v)
              }
              out.push(combined)
            }
          }
        RightSemi =>
          for ri = 0; ri < rrows.length(); ri = ri + 1 {
            if right_matched[ri] {
              out.push(rrows[ri].copy())
            }
          }
        RightAnti =>
          for ri = 0; ri < rrows.length(); ri = ri + 1 {
            if !right_matched[ri] {
              out.push(rrows[ri].copy())
            }
          }
        _ => ()
      }
      let post_filtered = match jn.post_join_filter {
        Some(pf) => {
          let kept : Array[Array[Value]] = []
          for r in out {
            if self.eval_bool(pf, r) {
              kept.push(r)
            }
          }
          kept
        }
        None => out
      }
      let pre_arity = match jn.join_type {
        LeftSemi | LeftAnti => larity
        RightSemi | RightAnti => rarity
        _ => larity + rarity
      }
      let out_arity = match jn.common.emit_kind {
        Direct => pre_arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(post_filtered, jn.common), out_arity)
    }
    Aggregate(ag) => {
      let (rows, _) = self.eval_rel(ag.input)
      let key_exprs : Array[Expression] = if ag.groupings.length() == 1 {
        ag.groupings[0].expression_references.map(fn(r) {
          ag.grouping_expressions[r.reinterpret_as_int()]
        })
      } else {
        ag.grouping_expressions
      }
      let out : Array[Array[Value]] = []
      if key_exprs.length() == 0 {
        let row : Array[Value] = []
        for m in ag.measures {
          row.push(eval_measure(self, m, rows))
        }
        out.push(row)
      } else {
        let group_order : Array[String] = []
        let group_keys : Map[String, Array[Value]] = Map([])
        let group_buckets : Map[String, Array[Array[Value]]] = Map([])
        for r in rows {
          let kv : Array[Value] = []
          for ke in key_exprs {
            kv.push(self.eval_expr(ke, r))
          }
          let k = row_key(kv)
          match group_buckets.get(k) {
            Some(bucket) => bucket.push(r)
            None => {
              group_order.push(k)
              group_keys[k] = kv
              group_buckets[k] = [r]
            }
          }
        }
        for k in group_order {
          let row = group_keys[k].copy()
          let bucket = group_buckets[k]
          for m in ag.measures {
            row.push(eval_measure(self, m, bucket))
          }
          out.push(row)
        }
      }
      let pre_arity = key_exprs.length() + ag.measures.length()
      let out_arity = match ag.common.emit_kind {
        Direct => pre_arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(out, ag.common), out_arity)
    }
    Sort(so) => {
      let (rows, arity) = self.eval_rel(so.input)
      let sorted = sort_rows(self, so.sorts, rows)
      let out_arity = match so.common.emit_kind {
        Direct => arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(sorted.map(fn(r) { r.row }), so.common), out_arity)
    }
    Fetch(fe) => {
      let (rows, arity) = self.eval_rel(fe.input)
      let (start, stop) = self.window_bounds(
        fe.offset_expr,
        fe.count_expr,
        rows.length(),
      )
      let sliced : Array[Array[Value]] = []
      for i = start; i < stop; i = i + 1 {
        sliced.push(rows[i])
      }
      let out_arity = match fe.common.emit_kind {
        Direct => arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(sliced, fe.common), out_arity)
    }
    TopN(tn) => {
      let (rows, arity) = self.eval_rel(tn.input)
      let sorted = sort_rows(self, tn.sorts, rows)
      let (start, end_row) = self.window_bounds(
        tn.offset,
        tn.count,
        sorted.length(),
      )
      let mut stop = end_row
      let sliced : Array[Array[Value]] = []
      if tn.mode == WithTies && stop > start && stop < sorted.length() {
        let last_row = sorted[stop - 1]
        while stop < sorted.length() &&
              compare_sort_keys(tn.sorts, last_row.keys, sorted[stop].keys) == 0 {
          stop += 1
        }
      }
      for i = start; i < stop; i = i + 1 {
        sliced.push(sorted[i].row)
      }
      let out_arity = match tn.common.emit_kind {
        Direct => arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(sliced, tn.common), out_arity)
    }
    Set(st) => {
      if st.inputs.length() < 2 {
        raise UnsupportedOperator("SetRel with < 2 inputs")
      }
      let (first, arity) = self.eval_rel(st.inputs[0])
      let acc = self.eval_set_rows(st, first)
      let out_arity = match st.common.emit_kind {
        Direct => arity
        Emit(m) => m.length()
      }
      (apply_emit_rows(acc, st.common), out_arity)
    }
  }
}

///|
pub fn eval_plan(plan : Plan, db : Database) -> Table raise EvalError {
  if plan.relations.length() == 0 {
    raise EmptyPlan
  }
  let ctx : EvalCtx = { db, funcs: plan_func_map(plan), }
  match plan.relations[0] {
    Root(rr) => {
      let (rows, _) = ctx.eval_rel(rr.input)
      { names: rr.names.copy(), rows, }
    }
    Rel(r) => {
      let (rows, _) = ctx.eval_rel(r)
      { names: [], rows, }
    }
  }
}
