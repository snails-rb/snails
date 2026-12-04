# The logger tests hand this sink to the logger transport; it holds no app
# state. A selected bundle loads it only when a logger delivery case is in
# the run.
class RaisingTransport
  def initialize
    @calls = 0
  end

  def calls
    @calls
  end

  def deliver(records)
    @calls = @calls + 1
    raise "transport down"
  end
end
