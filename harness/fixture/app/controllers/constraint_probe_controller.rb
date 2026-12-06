# The path-constraint target: a request reaches `show` only when the router
# accepted the id's `c_` format; any other segment is a route miss.
class HarnessConstraintProbeController < ApplicationController
  def show
    render(json: { "id" => params["id"] })
  end
end
