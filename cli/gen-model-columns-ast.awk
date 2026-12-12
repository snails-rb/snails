# Reads one `spinel --dump-ast` output and prints the model facts the
# emitter needs, one tab-separated line:
#
#   <path> <declared class> <table> <datetime override> <date override> <json columns> <boolean override> <boolean columns> <enums>
#
# Empty lists print as "-". A file without a Sqlx::Base model prints nothing
# and exits 0; anything the reader cannot represent fails with exit 2.
#
# A model's superclass may be declared in another file (an indirect
# Sqlx::Base subclass), so detection runs in three passes over this file,
# as in gen-form-readers: edges_only prints EDGE class->superclass lines,
# resolve_only turns those edges into MODEL lines (every class whose chain
# reaches Sqlx::Base) and ABSTRACT lines (resolved classes another class
# inherits from), and the default facts pass prints facts for classes in
# the set named by `modelset`, skipping abstract members named by
# `abstractset` when they declare no table_name.
#
# Every lookup goes through node ids, never dump order: spinel revs order the
# dump differently (one prints attributes before children, the next after),
# while the id graph is the same.
#
# Invoked by cli/gen-model-columns.sh; POSIX awk only.

function fail(message) {
  if (probe) exit 0
  printf "[gen-model-columns] %s: %s\n", path, message > "/dev/stderr"
  failed = 1
  exit 2
}

# The first child of a statements node is the value of an endless def body.
function first_statement(statements,    n, parts) {
  if (!(statements in type)) return ""
  n = split(array[statements, "body"], parts, ",")
  return n >= 1 ? parts[1] : ""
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

function join_name(prefix, name) {
  return prefix == "" ? name : prefix "::" name
}

# The model's enclosing module scopes, outermost first. A model declared
# inside a class is refused: the generated file reopens each scope as a
# module, and a class cannot be reopened that way.
function enclosing_namespace(id,    out, up, scope) {
  out = ""
  up = parent[id]
  while (up != "") {
    if (type[up] == "ClassNode") {
      scope = resolve_const(reference[up, "constant_path"])
      fail("a model declared inside class " (scope == "" ? "?" : scope) \
           " is not supported — declare the model inside modules")
    }
    if (type[up] == "ModuleNode") {
      scope = resolve_const(reference[up, "constant_path"])
      if (scope == "") fail("unreadable module constant path")
      out = out == "" ? scope : scope "::" out
    }
    up = parent[up]
  }
  return out
}

function model_name(id,    path, parts, n, i, namespace) {
  path = resolve_const(reference[id, "constant_path"])
  if (path == "") fail("unreadable class constant path")
  n = split(path, parts, "::")
  namespace = enclosing_namespace(id)
  for (i = 1; i < n; i++) namespace = join_name(namespace, parts[i])
  return join_name(namespace, parts[n])
}

# The class name as the edge pass records it and the facts pass looks it up
# in the model set: constant path plus enclosing module scopes. Unlike
# model_name it never fails — a class scope above simply contributes
# nothing, and the facts pass refuses a real model there through
# model_name.
function edge_name(id,    path, parts, n, i, namespace, up, scope) {
  path = resolve_const(reference[id, "constant_path"])
  if (path == "") return ""
  namespace = ""
  up = parent[id]
  while (up != "") {
    if (type[up] == "ModuleNode") {
      scope = resolve_const(reference[up, "constant_path"])
      if (scope != "") namespace = namespace == "" ? scope : scope "::" namespace
    }
    up = parent[up]
  }
  n = split(path, parts, "::")
  for (i = 1; i < n; i++) namespace = join_name(namespace, parts[i])
  return join_name(namespace, parts[n])
}

function literal_string(id) {
  return type[id] == "StringNode" ? string[id, "content"] : ""
}

function literal_string_list(id,    n, parts, i, out) {
  if (!(id in type) || type[id] != "ArrayNode") return ""
  n = split(array[id, "elements"], parts, ",")
  out = ""
  for (i = 1; i <= n; i++) {
    if (parts[i] == "") continue
    if (type[parts[i]] != "StringNode") return ""
    out = out (out == "" ? "" : " ") string[parts[i], "content"]
  }
  return out
}

# A declaration is a class method: either `def self.name` in the class body
# or a def inside `class << self`. An instance method with the same name is
# a domain method, not a declaration.
function defines_singleton(node,    receiver) {
  receiver = reference[node, "receiver"]
  if (receiver == "" || receiver < 0) return 0
  return type[receiver] == "SelfNode"
}

# A generated member name must be a plain method name: a lowercase letter or
# underscore first, then word characters, and never a Ruby keyword.
function valid_member_word(word) {
  return word ~ /^[a-z_][a-zA-Z0-9_]*$/ && !(word in reserved_word)
}

# Collect one enum declaration: a constant assignment in the class body whose
# value is a literal `enum(column, label: value, ...)` call, bare or on
# Sqlx::Base. The encoded spec joins the facts line as
# CONST:column=label=value|label=value — every part is identifier-shaped (the
# values are integers), so the separators cannot appear inside a part. Any
# other shape fails here instead of generating a partial member set.
function scan_enum(write,    call, receiver, resolved, args, n, parts, i, col, hash, elements, m, els, el, key, valnode, label, value, pairs, const_name) {
  call = reference[write, "value"]
  if (!(call in type) || type[call] != "CallNode") return
  if (string[call, "name"] != "enum") return
  receiver = reference[call, "receiver"]
  if (!(receiver == "" || receiver < 0)) {
    resolved = resolve_const(receiver)
    if (resolved == "") fail("enum declaration receiver is unreadable — use enum(...) or Sqlx::Base.enum(...)")
    if (resolved != "Sqlx::Base") return
  }
  args = reference[call, "arguments"]
  if (!(args in type) || type[args] != "ArgumentsNode") {
    fail("enum declaration must be enum(column, label: value, ...) with literal arguments")
  }
  n = split(array[args, "arguments"], parts, ",")
  if (n != 2) fail("enum declaration must be enum(column, label: value, ...)")
  if (type[parts[1]] == "SymbolNode") col = string[parts[1], "value"]
  else if (type[parts[1]] == "StringNode") col = string[parts[1], "content"]
  else fail("enum column must be a Symbol or String literal")
  if (!valid_member_word(col)) fail("enum column " col " cannot name a generated reader")
  hash = parts[2]
  if (type[hash] != "KeywordHashNode") fail("enum pairs must be a literal hash")
  elements = array[hash, "elements"]
  m = split(elements, els, ",")
  const_name = string[write, "name"]
  if ((cur_class, const_name) in enum_const_seen) fail("conflicting enum declarations for " const_name)
  pairs = ""
  for (i = 1; i <= m; i++) {
    el = els[i]
    if (el == "") continue
    if (type[el] != "AssocNode") fail("enum pairs must be literal label: value pairs")
    key = reference[el, "key"]
    if (type[key] != "SymbolNode") fail("enum labels must be Symbols")
    label = string[key, "value"]
    if (!valid_member_word(label)) fail("enum label " label " cannot name generated methods")
    if ((cur_class, const_name, label) in enum_label_seen) fail("enum label " label " is declared twice in " const_name)
    enum_label_seen[cur_class, const_name, label] = 1
    valnode = reference[el, "value"]
    if (type[valnode] != "IntegerNode") fail("enum values must be Integer literals")
    value = intvalue[valnode]
    if (value == "") fail("unreadable enum value for label " label)
    if ((cur_class, const_name, value) in enum_value_seen) fail("enum value " value " is declared twice in " const_name)
    enum_value_seen[cur_class, const_name, value] = 1
    pairs = pairs (pairs == "" ? "" : "|") label "=" value
  }
  if (pairs == "") fail("enum declaration is empty")
  enum_const_seen[cur_class, const_name] = 1
  enum_call_seen[cur_class, call] = 1
  enums = enums (enums == "" ? "" : ";") const_name ":" col "=" pairs
}

# An enum call inside the model class that scan_body did not record — nested
# in a condition or a method, or assigned to a local — would generate no
# members and surface only as a missing method. Refuse it instead.
function check_nested_enums(class_id,    id, receiver, resolved, up, present) {
  for (id in type) {
    if (type[id] != "CallNode") continue
    if (string[id, "name"] != "enum") continue
    if ((cur_class, id) in enum_call_seen) continue
    receiver = reference[id, "receiver"]
    present = !(receiver == "" || receiver < 0)
    resolved = present ? resolve_const(receiver) : ""
    if (present && resolved != "" && resolved != "Sqlx::Base") continue
    up = parent[id]
    while (up != "") {
      if (up == class_id) {
        fail("enum must be declared as a constant assignment in the model class body: STATUS = enum(column, label: value, ...)")
      }
      up = parent[up]
    }
  }
}

# Collect the class-level declarations the generator reads: the table name,
# the explicit type-override lists, and the enum declarations. Method
# definitions are not reader overrides — the generated reader is a default
# that the model's own instance method wins over at runtime.
function scan_body(body, singleton,    n, parts, i, node, name, value, is_singleton) {
  if (body == "" || !(body in type)) return
  n = split(array[body, "body"], parts, ",")
  for (i = 1; i <= n; i++) {
    node = parts[i]
    if (node == "") continue
    if (type[node] == "DefNode") {
      is_singleton = singleton || defines_singleton(node)
      if (!is_singleton) continue
      name = string[node, "name"]
      if (name == "table_name") {
        value = literal_string(first_statement(reference[node, "body"]))
        if (value == "") fail("table_name must be a literal string on the def")
        if (table != "" && table != value) fail("conflicting table_name declarations")
        table = value
      } else if (name == "datetime_columns") {
        datetime_override = 1
      } else if (name == "date_columns") {
        date_override = 1
      } else if (name == "json_columns") {
        value = literal_string_list(first_statement(reference[node, "body"]))
        if (value == "" && !has_empty_array(reference[node, "body"]))
          fail("json_columns must be a literal string array (%w[...] or [])")
        if (json != "" && json != value) fail("conflicting json_columns declarations")
        json = value
      } else if (name == "boolean_columns") {
        value = literal_string_list(first_statement(reference[node, "body"]))
        if (value == "" && !has_empty_array(reference[node, "body"]))
          fail("boolean_columns must be a literal string array (%w[...] or [])")
        if (boolean_declared && bool_list != value)
          fail("conflicting boolean_columns declarations")
        boolean_declared = 1
        bool_list = value
        boolean_override = 1
      }
    } else if (type[node] == "ConstantWriteNode" && !singleton) {
      scan_enum(node)
    } else if (type[node] == "SingletonClassNode") {
      scan_body(reference[node, "body"], 1)
    }
  }
}

# `def self.json_columns = []` — an empty literal array, and nothing else.
function has_empty_array(statements,    value) {
  value = first_statement(statements)
  return type[value] == "ArrayNode" && array[value, "elements"] == ""
}

# A model class created at runtime carries no `class` line, so the schema walk
# would never see it: it would be missed silently. It fails here instead.
function dynamic_model(id,    receiver, arguments, node) {
  if (type[id] != "CallNode") return 0
  if (string[id, "name"] != "new") return 0
  receiver = resolve_const(reference[id, "receiver"])
  if (receiver != "Class") return 0
  node = first_argument(reference[id, "arguments"])
  return resolve_const(node) == "Sqlx::Base"
}

function first_argument(arguments,    n, parts) {
  if (!(arguments in type) || type[arguments] != "ArgumentsNode") return ""
  n = split(array[arguments, "arguments"], parts, ",")
  return n >= 1 ? parts[1] : ""
}

BEGIN {
  split("alias and begin BEGIN break case class def do else elsif end ensure false for if in module next nil not or redo rescue retry return self super then true undef unless until when while yield __FILE__ __LINE__ __ENCODING__", reserved_list, " ")
  for (reserved_i in reserved_list) reserved_word[reserved_list[reserved_i]] = 1
  if (modelset != "") {
    while ((getline line < modelset) > 0) model_set[line] = 1
    close(modelset)
  }
  if (abstractset != "") {
    while ((getline line < abstractset) > 0) abstract_set[line] = 1
    close(abstractset)
  }
  edge_count = 0
}

/^EDGE\t/ {
  edge_count++
  edge_names[edge_count] = $2
  edge_super[$2] = $3
  next
}

/^SOURCE_FILE / { path = substr($0, 13); next }
/^N / { type[$2] = $3; next }
/^R / {
  if ($4 != "" && $4 + 0 > 0) parent[$4] = $2
  reference[$2, $3] = $4
  next
}
/^A / {
  n = split($4, parts, ",")
  for (k = 1; k <= n; k++) if (parts[k] != "") parent[parts[k]] = $2
  array[$2, $3] = $4
  next
}
/^S / {
  value = $0
  sub(/^S [^ ]+ [^ ]+ /, "", value)
  string[$2, $3] = value
  next
}
/^I / {
  if ($3 == "value") intvalue[$2] = $4
  next
}

END {
  if (resolve_only) {
    for (i = 1; i <= edge_count; i++) {
      if (edge_super[edge_names[i]] == "Sqlx::Base") resolved[edge_names[i]] = 1
    }
    changed = 1
    while (changed) {
      changed = 0
      for (i = 1; i <= edge_count; i++) {
        name = edge_names[i]
        if (!(name in resolved) && (edge_super[name] in resolved)) {
          resolved[name] = 1
          changed = 1
        }
      }
    }
    for (i = 1; i <= edge_count; i++) {
      if (edge_names[i] in resolved && (edge_super[edge_names[i]] in resolved)) {
        abstract[edge_super[edge_names[i]]] = 1
      }
    }
    for (name in resolved) printf "MODEL\t%s\n", name
    for (name in abstract) printf "ABSTRACT\t%s\n", name
    exit 0
  }
  if (failed) exit 2
  if (edges_only) {
    for (id in type) {
      if (type[id] != "ClassNode") continue
      name = edge_name(id)
      if (name == "") continue
      super_name = resolve_const(reference[id, "superclass"])
      printf "EDGE\t%s\t%s\n", name, (super_name == "" ? "-" : super_name)
    }
    exit 0
  }
  models = 0
  for (id in type) {
    if (dynamic_model(id)) fail("a Sqlx::Base model created with Class.new cannot carry generated columns — declare a class")
    if (type[id] != "ClassNode") continue
    if (modelset != "") {
      if (!(edge_name(id) in model_set)) continue
    } else if (resolve_const(reference[id, "superclass"]) != "Sqlx::Base") continue
    name = model_name(id)
    cur_class = name
    table = ""; datetime_override = 0; date_override = 0; json = ""
    boolean_override = 0; boolean_declared = 0; bool_list = ""; enums = ""
    scan_body(reference[id, "body"], 0)
    check_nested_enums(id)
    if (table == "" && !(name in abstract_set)) fail("model " name " must declare table_name as a class method (def self.table_name or class << self)")
    if (table == "" && enums != "") fail("model " name " declares an enum in an abstract model — declare the enum in the concrete model")
    if (table == "") continue
    models++
    if (json == "") json = "-"
    if (bool_list == "") bool_list = "-"
    printf "%s\t%s\t%s\t%d\t%d\t%s\t%d\t%s\t%s\n", path, name, table, datetime_override, date_override, json, boolean_override, bool_list, (enums == "" ? "-" : enums)
  }
  if (models > 1) fail("more than one Sqlx::Base model in one file — one model per file")
  if (models == 0) exit 0
  if (probe && models > 0) exit 0
}
