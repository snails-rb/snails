# Reads one `spinel --dump-ast` output and prints the form attributes the
# reader generator needs, one tab-separated line per form:
#
#   <path> <form class> <attribute: type: defaulted>...
#
# The third attribute field is 1 when the declaration carries `default:`.
#
# A form with no attribute declarations prints "-". A file without a
# Snails::Form class prints nothing. Anything the reader cannot represent
# fails with exit 2.
#
# A form's superclass may be declared in another file (an indirect
# Snails::Form subclass), so detection runs in three passes over this file:
# edges_only prints EDGE class->superclass lines, resolve_only turns those
# edges into the form set (every class whose chain reaches Snails::Form),
# and the default facts pass prints attributes for classes in the set
# named by `setfile`.
#
# Every lookup goes through node ids, never dump order: spinel revisions
# order the dump differently, while the id graph stays the same.
#
# Invoked by cli/gen-form-readers.sh; POSIX awk only.

function fail(message) {
  if (probe) exit 0
  printf "[gen-form-readers] %s: %s\n", path, message > "/dev/stderr"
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

# The form's enclosing module scopes, outermost first. A form declared inside a
# class is refused: the generated file reopens each scope as a module, and a
# class cannot be reopened that way.
function enclosing_namespace(id,    out, up, scope) {
  out = ""
  up = parent[id]
  while (up != "") {
    if (type[up] == "ClassNode") {
      scope = resolve_const(reference[up, "constant_path"])
      fail("a form declared inside class " (scope == "" ? "?" : scope) \
           " is not supported — declare the form inside modules")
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

function form_name(id,    path, parts, n, i, namespace) {
  path = resolve_const(reference[id, "constant_path"])
  if (path == "") fail("unreadable class constant path")
  n = split(path, parts, "::")
  namespace = enclosing_namespace(id)
  for (i = 1; i < n; i++) namespace = join_name(namespace, parts[i])
  return join_name(namespace, parts[n])
}

# The class name as the edge pass records it and the facts pass looks it up
# in the form set: constant path plus enclosing module scopes. Unlike
# form_name it never fails — a class scope above simply contributes
# nothing, and the facts pass refuses a real form there through form_name.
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

function known_type(value) {
  return value == "string" || value == "integer" || value == "float" \
      || value == "time" || value == "hash" || value == "array" \
      || value == "boolean"
}

# Read the `default:` keyword hash of one declaration. The reader type is the
# only thing the generator needs from it: a declared default means the field is
# never nil after `new`. Any other option is refused so a typo cannot leave the
# field silently nilable.
function default_declared(options_node,    count, elements, i, assoc, key_node) {
  if (type[options_node] != "KeywordHashNode") {
    fail("attribute options must be named arguments")
  }
  count = split(array[options_node, "elements"], elements, ",")
  for (i = 1; i <= count; i++) {
    assoc = elements[i]
    if (type[assoc] != "AssocNode") fail("attribute options must be named arguments")
    key_node = reference[assoc, "key"]
    if (type[key_node] != "SymbolNode") fail("attribute options must be named arguments")
    if (string[key_node, "value"] != "default") {
      fail("attribute has no option :" string[key_node, "value"] " (allowed: default)")
    }
  }
  return count == 1
}

# Read the direct `attribute :name, :type[, default: value]` calls in a form
# class body. A declaration inside a conditional, loop, or method is refused:
# the generator cannot know which fields it would add.
function scan_body(body, form,    n, parts, i, node, arguments_node, arg_count, \
                   arg_parts, name_node, type_node, name, attr_type, defaulted) {
  if (body == "" || !(body in type)) return
  n = split(array[body, "body"], parts, ",")
  for (i = 1; i <= n; i++) {
    node = parts[i]
    if (node == "") continue
    if (type[node] != "CallNode") continue
    if (string[node, "name"] != "attribute") continue
    if (reference[node, "receiver"] != -1) fail("attribute must be called without a receiver")
    arguments_node = reference[node, "arguments"]
    if (!(arguments_node in type) || type[arguments_node] != "ArgumentsNode") {
      fail("attribute needs an attribute name and a type")
    }
    arg_count = split(array[arguments_node, "arguments"], arg_parts, ",")
    if (arg_count != 2 && arg_count != 3) {
      fail("attribute takes an attribute name, a type, and optionally default:")
    }
    name_node = arg_parts[1]
    type_node = arg_parts[2]
    if (type[name_node] != "SymbolNode") fail("attribute name must be a Symbol")
    if (type[type_node] != "SymbolNode") fail("attribute type must be a Symbol")
    name = string[name_node, "value"]
    attr_type = string[type_node, "value"]
    if (!known_type(attr_type)) fail("unknown attribute type :" attr_type)
    defaulted = 0
    if (arg_count == 3) defaulted = default_declared(arg_parts[3])
    if ((form, name) in attribute_seen) fail("attribute :" name " is declared twice")
    attribute_seen[form, name] = 1
    attributes[form] = attributes[form] (attributes[form] == "" ? "" : " ") name ":" attr_type ":" defaulted
  }
}

# The nearest enclosing form class, or "" for a node outside a form.
function enclosing_form(id,    up) {
  up = parent[id]
  while (up != "") {
    if (type[up] == "ClassNode" && (edge_name(up) in form_set)) return up
    up = parent[up]
  }
  return ""
}

BEGIN {
  if (setfile != "") {
    while ((getline line < setfile) > 0) form_set[line] = 1
    close(setfile)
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
/^I / { next }

END {
  if (resolve_only) {
    for (i = 1; i <= edge_count; i++) {
      if (edge_super[edge_names[i]] == "Snails::Form") resolved[edge_names[i]] = 1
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
    for (name in resolved) print name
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
  forms = 0
  for (id in type) {
    if (type[id] != "ClassNode") continue
    if (!(edge_name(id) in form_set)) continue
    forms++
    name = form_name(id)
    if (name in form_seen) fail("form " name " is declared more than once")
    form_seen[name] = 1
    attributes[name] = ""
    scan_body(reference[id, "body"], name)
    form_ids[forms] = id
    form_names[forms] = name
  }
  # A declaration inside a conditional or method in a form class is not a
  # direct body child; fail instead of silently leaving out a reader.
  for (id in type) {
    if (type[id] != "CallNode" || string[id, "name"] != "attribute") continue
    form_id = enclosing_form(id)
    if (form_id == "" ) continue
    if (parent[id] != reference[form_id, "body"]) {
      fail("attribute must be declared directly in the form class body")
    }
  }
  if (forms == 0) exit 0
  for (i = 1; i <= forms; i++) {
    name = form_names[i]
    list = attributes[name]
    if (list == "") list = "-"
    printf "%s\t%s\t%s\n", path, name, list
  }
}
