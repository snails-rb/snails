# Loads app/controllers/concerns/, any application_controller (the base class),
# then every other controller under app/controllers/.
#
# The only controller load edge — config/routes.rb declares the route table and
# nothing else. Scan order is load order; `controllers/**/*` recurses. A file
# named application_controller.rb loads before the recursive sweep, so a
# subclass never defines before its base at any folder depth. Two base tiers
# (e.g. Admin::ApplicationController < Api::ApplicationController) still need
# their own specs in dependency order — the seed covers the single-base layout.
# >>> snails generate
# scan: controllers/concerns/**
# scan: controllers/**/application_controller.rb
# scan: controllers/**/*
require_relative "../app/controllers/api/application_controller"
require_relative "../app/controllers/api/comments_controller"
require_relative "../app/controllers/api/posts_controller"
# <<< snails generate
