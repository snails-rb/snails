# Read one `spinel --dump-ast` output for config/routes.rb and print the
# items the path-helper generator needs, one tab-separated line each:
#
#   helper      <name> <verb> <default action>
#   call        <helper> <pattern> <controller> <action> <as> <line>
#   route       <verb> <pattern> <controller> <action> <as> <line>
#   resources   <pattern> <controller> <only> <as> <line>
#   resource    <pattern> <controller> <only> <as> <line>
#   deprecated  <full notice line> (positional format/only use)
#
# "-" marks an empty field. A row the reader cannot represent fails with exit 2
# — the generator never guesses a path.
#
# Rows are the literal array elements of `def self.table` (the deprecated
# array form), or the bare statements of its `collect` block: a verb-helper
# call, a Route.new call (array form only), or a `resources`/`resource`
# call (bare or splatted in the array form).
# Anything else — a computed path, a method call, a loop — cannot be resolved
# statically and is refused. Local helper definitions are learned from their
# parameters and the Route.new call in their body, so an `if` inside one no
# longer hides it. The expansion names are reserved: a local definition cannot
# replace them.
#
# A row may carry one trailing keyword hash. `as:` is the declared helper
# name (a literal Symbol; a single row's full name, or a resource's base); the
# generator reads it. `constraints:` is runtime data and never reaches a
# helper name. An expansion row also reads `format:`/`only:`; the positional
# forms still parse but emit a `deprecated` item. Any other keyword is
# refused so a misspelled option cannot become dead configuration.
#
# Invoked by cli/gen-route-helpers.sh; POSIX awk only.

function fail(message) {
  printf "[gen-route-helpers] config/routes.rb: %s\n", message > "/dev/stderr"
  failed = 1
  exit 2
}

function first_statement(statements,    n, parts) {
  if (!(statements in type)) return ""
  n = split(array[statements, "body"], parts, ",")
  return n >= 1 ? parts[1] : ""
}

function first_argument(arguments,    n, parts) {
  if (!(arguments in type)) return ""
  n = split(array[arguments, "arguments"], parts, ",")
  return n >= 1 ? parts[1] : ""
}

function argument_count(arguments,    n, parts) {
  if (!(arguments in type)) return 0
  n = split(array[arguments, "arguments"], parts, ",")
  if (n == 1 && parts[1] == "") return 0
  return n
}

function argument_at(arguments, position,    n, parts) {
  if (!(arguments in type)) return ""
  n = split(array[arguments, "arguments"], parts, ",")
  return position <= n ? parts[position] : ""
}

# A trailing keyword hash is an argument node of its own. `as:` names the
# helper; `constraints:` is runtime data and is not read here. On an
# expansion row, `format:`/`only:` are the keyword forms of the deprecated
# positional arguments; a positional use emits a `deprecated` item.
function keyword_count(arguments,    n, parts, i, count) {
  if (!(arguments in type)) return 0
  n = split(array[arguments, "arguments"], parts, ",")
  count = 0
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    if (type[parts[i]] == "KeywordHashNode") count++
  }
  return count
}

function positional_count(arguments) {
  return argument_count(arguments) - keyword_count(arguments)
}

function symbol_list_or_empty(node,    n, parts, i, out) {
  if (type[node] != "ArrayNode") return ""
  n = split(array[node, "elements"], parts, ",")
  out = ""
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    if (type[parts[i]] != "SymbolNode") return ""
    out = out (out == "" ? "" : " ") string[parts[i], "value"]
  }
  return out
}

function check_only_value(value, where,    n, parts, i) {
  if (type[value] == "NilNode") return
  if (type[value] != "ArrayNode")
    fail(where ": `only:` must be a literal symbol array or nil")
  n = split(array[value, "elements"], parts, ",")
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    if (type[parts[i]] != "SymbolNode")
      fail(where ": `only:` must be a literal symbol array or nil")
  }
}

function check_row_keywords(arguments, kind,    count, node, n, parts, i, assoc, key, value) {
  count = keyword_count(arguments)
  if (count == 0) return
  if (count > 1)
    fail("a row accepts at most one keyword argument")
  node = argument_at(arguments, argument_count(arguments))
  if (type[node] != "KeywordHashNode")
    fail("a keyword argument must be last")
  n = split(array[node, "elements"], parts, ",")
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    assoc = parts[i]
    if (type[assoc] != "AssocNode")
      fail("a row keyword must be a literal name: value pair")
    key = reference[assoc, "key"]
    if (type[key] != "SymbolNode")
      fail("a row keyword must be a symbol")
    value = reference[assoc, "value"]
    if (string[key, "value"] == "as") {
      if (type[value] != "SymbolNode")
        fail("as: must be a literal symbol")
    } else if (string[key, "value"] == "format" || string[key, "value"] == "only") {
      if (kind != "resources" && kind != "resource")
        fail("`" string[key, "value"] ":` is only accepted on a resources/resource row")
      if (string[key, "value"] == "format") {
        if (type[value] != "SymbolNode" && type[value] != "NilNode")
          fail("format: must be a literal symbol or nil")
      } else {
        check_only_value(value, "line " node_line(value))
      }
    } else if (string[key, "value"] != "constraints") {
      fail("unknown row keyword — only `as:`, `constraints:`, `format:`, and `only:` are accepted")
    }
  }
}

function keyword_value(arguments, name,    node, n, parts, i, assoc, key) {
  node = argument_at(arguments, argument_count(arguments))
  if (type[node] != "KeywordHashNode") return ""
  n = split(array[node, "elements"], parts, ",")
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    assoc = parts[i]
    key = reference[assoc, "key"]
    if (type[key] == "SymbolNode" && string[key, "value"] == name)
      return symbol_value(reference[assoc, "value"])
  }
  return ""
}

function keyword_assoc_value(arguments, name,    node, n, parts, i, assoc, key) {
  node = argument_at(arguments, argument_count(arguments))
  if (type[node] != "KeywordHashNode") return ""
  n = split(array[node, "elements"], parts, ",")
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    assoc = parts[i]
    key = reference[assoc, "key"]
    if (type[key] == "SymbolNode" && string[key, "value"] == name)
      return reference[assoc, "value"]
  }
  return ""
}

function resolve_const(id,    parent) {
  if (!(id in type)) return ""
  if (type[id] == "ConstantReadNode") return string[id, "name"]
  if (type[id] == "ConstantPathNode") {
    parent = reference[id, "parent"]
    if (parent == "" || parent < 0) return string[id, "name"]
    return resolve_const(parent) "::" string[id, "name"]
  }
  return ""
}

function last_segment(path,    n, parts) {
  n = split(path, parts, "::")
  return parts[n]
}

function literal_string(id) {
  return type[id] == "StringNode" ? string[id, "content"] : ""
}

function symbol_value(id) {
  return type[id] == "SymbolNode" ? string[id, "value"] : ""
}

function node_line(id) {
  return integer[id, "node_line"] + 0
}

# The receiver of a call: "" (none), "self", or a resolved constant path.
function receiver_text(id,    receiver) {
  receiver = reference[id, "receiver"]
  if (receiver == "" || receiver < 0) return ""
  if (type[receiver] == "SelfNode") return "self"
  return resolve_const(receiver)
}

function require_string(id, what) {
  if (type[id] != "StringNode") fail(what " must be a literal string")
  return string[id, "content"]
}

function require_const(id, what,    name) {
  name = resolve_const(id)
  if (name == "") fail(what " must be a literal constant (a controller class)")
  return name
}

# The verb of the Route.new a helper body builds. A helper only constructs a
# row, so its body is scanned for that call rather than read line by line.
function route_verb_in(id,    i, verb) {
  if (type[id] == "CallNode" && string[id, "name"] == "new" &&
      last_segment(receiver_text(id)) == "Route") {
    return literal_string(first_argument(reference[id, "arguments"]))
  }
  for (i = 1; i <= kid_count[id]; i++) {
    verb = route_verb_in(kid[id, i])
    if (verb != "") return verb
  }
  return ""
}

# The action default of `def self.x(path, controller, action = :create)`.
function default_action(parameters,    n, parts, i, node) {
  if (!(parameters in type)) return ""
  n = split(array[parameters, "optionals"], parts, ",")
  for (i = 1; i <= n; i++) {
    node = parts[i]
    if (node == "") continue
    if (string[node, "name"] == "action") return symbol_value(reference[node, "value"])
  }
  return ""
}

function learn_helpers(def_id) {
  if (string[def_id, "name"] == "resources" || string[def_id, "name"] == "resource")
    fail("line " node_line(def_id) ": " string[def_id, "name"] " is a route DSL expansion; a local definition cannot replace it")
  local_defs[string[def_id, "name"]] = 1
  printf "helper\t%s\t%s\t%s\n", string[def_id, "name"], route_verb_in(reference[def_id, "body"]),
         default_action(reference[def_id, "parameters"])
}

function emit_call(id,    local_args, count, as) {
  local_args = reference[id, "arguments"]
  check_row_keywords(local_args, "call")
  count = positional_count(local_args)
  if (count < 2 || count > 3)
    fail("line " node_line(id) ": " string[id, "name"] " takes path, controller, an optional action, and optional as/constraints keywords")
  if (count == 3 && type[argument_at(local_args, 3)] != "SymbolNode")
    fail("line " node_line(id) ": " string[id, "name"] " action must be a literal symbol")
  as = keyword_value(local_args, "as")
  if (as == "") as = "-"
  printf "call\t%s\t%s\t%s\t%s\t%s\t%d\n", string[id, "name"],
         require_string(argument_at(local_args, 1), string[id, "name"] " path"),
         require_const(argument_at(local_args, 2), string[id, "name"] " controller"),
         (count == 3 ? symbol_value(argument_at(local_args, 3)) : "-"),
         as, node_line(id)
}

function emit_route(id,    local_args, as) {
  local_args = reference[id, "arguments"]
  check_row_keywords(local_args, "route")
  if (positional_count(local_args) != 4)
    fail("line " node_line(id) ": Route.new takes verb, path, controller, and action")
  if (type[argument_at(local_args, 4)] != "SymbolNode")
    fail("line " node_line(id) ": Route.new action must be a literal symbol")
  as = keyword_value(local_args, "as")
  if (as == "") as = "-"
  printf "route\t%s\t%s\t%s\t%s\t%s\t%d\n",
         require_string(argument_at(local_args, 1), "Route.new verb"),
         require_string(argument_at(local_args, 2), "Route.new path"),
         require_const(argument_at(local_args, 3), "Route.new controller"),
         symbol_value(argument_at(local_args, 4)),
         as, node_line(id)
}

function emit_expansion(kind, id,    local_args, count, only, as, local_only, i, n, parts, pos_format, pos_only, kw_format, kw_only) {
  local_args = reference[id, "arguments"]
  check_row_keywords(local_args, kind)
  count = positional_count(local_args)
  if (count < 2 || count > 4)
    fail("line " node_line(id) ": " kind " takes path, controller, and optional format/only — give them by keyword (`format:`/`only:`); a further positional argument cannot run")
  pos_format = count >= 3 ? argument_at(local_args, 3) : ""
  pos_only = count >= 4 ? argument_at(local_args, 4) : ""
  kw_format = keyword_assoc_value(local_args, "format")
  kw_only = keyword_assoc_value(local_args, "only")
  if (type[pos_format] == "SymbolNode" && type[kw_format] == "SymbolNode")
    fail("line " node_line(id) ": " kind ": give `format` by keyword or position, not both")
  if (type[pos_only] == "ArrayNode" && type[kw_only] == "ArrayNode")
    fail("line " node_line(id) ": " kind ": give `only` by keyword or position, not both")
  if (type[pos_format] == "SymbolNode" || type[pos_only] == "ArrayNode")
    printf "deprecated\t[snails] `%s` positional `format`/`only` arguments is deprecated and will be removed in 1.8.0. Use `format:`/`only:` keywords instead.\n", kind
  only = "-"
  if (type[kw_only] == "ArrayNode") {
    only = symbol_list_or_empty(kw_only)
    if (only == "") only = "-"
  } else if (count == 4) {
    local_only = argument_at(local_args, 4)
    if (type[local_only] == "ArrayNode") {
      n = split(array[local_only, "elements"], parts, ",")
      only = ""
      for (i = 1; i <= n; i++) {
        if (parts[i] == "") continue
        if (type[parts[i]] != "SymbolNode")
          fail("line " node_line(id) ": " kind " only: must be a literal symbol array")
        only = only (only == "" ? "" : " ") string[parts[i], "value"]
      }
      if (only == "") only = "-"
    } else if (type[local_only] != "NilNode") {
      fail("line " node_line(id) ": " kind " only: must be a list of symbols or nil")
    }
  }
  as = keyword_value(local_args, "as")
  if (as == "") as = "-"
  printf "%s\t%s\t%s\t%s\t%s\t%d\n", kind,
         require_string(argument_at(local_args, 1), kind " path"),
         require_const(argument_at(local_args, 2), kind " controller"),
         only, as, node_line(id)
}

function emit_resources(id) {
  emit_expansion("resources", id)
}

function emit_resource(id) {
  emit_expansion("resource", id)
}

function table_element(id,    name, receiver, inner) {
  if (type[id] == "SplatNode") {
    inner = reference[id, "expression"]
    if (type[inner] != "CallNode" || (string[inner, "name"] != "resources" && string[inner, "name"] != "resource") || receiver_text(inner) != "")
      fail("line " node_line(id) ": a splat in the table must wrap a resources(...) or resource(...) call")
    if (string[inner, "name"] == "resources") emit_resources(inner)
    else emit_resource(inner)
    return
  }
  if (type[id] != "CallNode")
    fail("line " node_line(id) ": unsupported table row (" type[id] ") — rows are literal get/post/put/delete, Route.new, resources, or resource calls")
  name = string[id, "name"]
  receiver = receiver_text(id)
  if (name == "resources" && receiver == "") { emit_resources(id); return }
  if (name == "resource" && receiver == "") { emit_resource(id); return }
  if (name == "new" && last_segment(receiver) == "Route") { emit_route(id); return }
  if (receiver == "" || receiver == "self") { emit_call(id); return }
  fail("line " node_line(id) ": unsupported table row " receiver "." name " — a row is a literal declaration, not a method call")
}

# One statement of the collect block. Only bare core calls collect rows
# at runtime, so anything else — Route.new, a local helper, a splat —
# is refused here instead of being generated as a row that never lands
# in the table.
function collect_statement(id,    name, receiver) {
  if (type[id] == "SplatNode")
    fail("line " node_line(id) ": a splat is not a collect row — declare the bare resources/resource call")
  if (type[id] != "CallNode")
    fail("line " node_line(id) ": unsupported collect row (" type[id] ") — rows are bare get/post/put/delete, resources, or resource calls")
  name = string[id, "name"]
  receiver = receiver_text(id)
  if (name == "new" && last_segment(receiver) == "Route")
    fail("line " node_line(id) ": Route.new is not a collect row — use a verb helper (get/post/put/delete)")
  if (receiver != "")
    fail("line " node_line(id) ": unsupported collect row " receiver "." name " — a collect row is a bare core helper call")
  if (name == "resources") { emit_resources(id); return }
  if (name == "resource") { emit_resource(id); return }
  if (name == "get" || name == "post" || name == "put" || name == "delete") {
    if (name in local_defs)
      fail("line " node_line(id) ": collect calls the core `" name "` helper — remove the local definition")
    emit_call(id)
    return
  }
  if (name in local_defs)
    fail("line " node_line(id) ": local helper `" name "` is not a collect row — call a core verb helper (get/post/put/delete) instead")
  fail("line " node_line(id) ": `" name "` is not a collect row — rows are bare get/post/put/delete, resources, or resource calls")
}

/^N / { type[$2] = $3; next }
/^I / { integer[$2, $3] = $4; next }
/^R / {
  if ($4 != "" && $4 + 0 > 0) {
    parent[$4] = $2
    kid[$2, ++kid_count[$2]] = $4
  }
  reference[$2, $3] = $4
  next
}
/^A / {
  n = split($4, parts, ",")
  for (k = 1; k <= n; k++) {
    if (parts[k] == "") continue
    parent[parts[k]] = $2
    kid[$2, ++kid_count[$2]] = parts[k]
  }
  array[$2, $3] = $4
  next
}
/^S / {
  value = $0
  sub(/^S [^ ]+ [^ ]+ /, "", value)
  string[$2, $3] = value
  next
}

END {
  if (failed) exit 2

  tables = 0
  for (id in type) {
    if (type[id] != "DefNode") continue
    if (string[id, "name"] != "table") {
      if (receiver_text(id) == "self") learn_helpers(id)
      continue
    }
    if (receiver_text(id) != "self") continue
    tables++
    table_id = id
  }
  if (tables == 0) fail("no `def self.table` — the generator reads the table method's literal array or its collect block")
  if (tables > 1) fail("more than one `def self.table` — the table has one declaration")

  body = reference[table_id, "body"]
  elements = first_statement(body)
  if (type[elements] == "CallNode" && string[elements, "name"] == "collect" && receiver_text(elements) == "") {
    statements = 0
    n = split(array[body, "body"], parts, ",")
    for (i = 1; i <= n; i++) if (parts[i] != "") statements++
    if (statements != 1)
      fail("`def self.table` must contain only the collect block")
    if (reference[elements, "arguments"] + 0 > 0)
      fail("`collect` takes no arguments — it collects the rows its block declares")
    block = reference[elements, "block"]
    if (type[block] != "BlockNode")
      fail("`collect` takes a block of route declarations")
    if (reference[block, "parameters"] + 0 > 0)
      fail("the `collect` block takes no parameters")
    stmts = reference[block, "body"]
    if (type[stmts] != "StatementsNode")
      fail("the `collect` block must contain route declarations")
    n = split(array[stmts, "body"], parts, ",")
    for (i = 1; i <= n; i++) {
      if (parts[i] == "") continue
      collect_statement(parts[i])
    }
  } else if (type[elements] == "ArrayNode") {
    printf "deprecated\t[snails] `def self.table` array form is deprecated and will be removed in 1.8.0. Use the collect block form instead.\n"
    n = split(array[elements, "elements"], parts, ",")
    for (i = 1; i <= n; i++) {
      if (parts[i] == "") continue
      table_element(parts[i])
    }
  } else {
    fail("`def self.table` must return a literal array or call `collect` — a computed table is not supported")
  }
}
