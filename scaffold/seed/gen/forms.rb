# Loads every form under app/forms/ — Snails::Form subclasses.
#
# Runs after the model group: a rule option may name a model constant at load
# time (`uniqueness: { model: User }`). A base form (`application_form.rb` at
# any depth) loads before the recursive sweep, so a subclass never declares
# against a missing base. Deeper base tiers need their own specs in
# dependency order, as with controllers.
# >>> snails generate
# scan: forms/**/application_form.rb
# scan: forms/**/*
# <<< snails generate
