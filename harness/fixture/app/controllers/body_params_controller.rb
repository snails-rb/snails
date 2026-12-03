# Body params probe — the action reads the params the dispatcher built from
# the request body, so a case can tell a payload that parsed from one that did
# not, and `require` gives the missing-parameter path a live caller through the
# Parameters object the controller receives.
class HarnessBodyParamsController < ApplicationController
  def show
    name = params.require(:name)
    render(json: { "name" => name })
  end
end
