module Snails
  # Explicit case runner — spinel has no autorun, so the caller names the
  # cases and the printed summary is the `.expected` snapshot.
  module HarnessRunner
    # run one class's cases and report them: one `ok`/`FAIL` line per case, then
    # a summary.
    #
    # @param klass [Class] the case class, instantiated fresh per case
    # @param names [Array[String]] the case method names to run
    # @return [void] does not return — the process exits 0 when every
    #   case passed and 1 when any failed
    def self.run(klass, names)
      failed = 0
      names.each do |name|
        instance = klass.new
        begin
          instance.send(name)
          puts "ok #{name}"
        rescue StandardError => e
          failed += 1
          puts "FAIL #{name}: #{e.class}: #{e.message}"
        end
      end
      if failed.zero?
        puts "#{klass.name}: #{names.size} tests passed"
        exit 0
      else
        puts "#{klass.name}: #{failed} of #{names.size} tests failed"
        exit 1
      end
    end
  end

  # DB wiring for this target — the server configures its own connection in
  # main.rb, which the harness graph never loads. Done only when the test
  # runner handed over an adapter source (sqlite DATABASE_PATH, or pg PG_URL):
  # the small core harness and HTTP-only apps run without a database.
  if ENV["DATABASE_PATH"] || ENV["PG_URL"]
    Sqlx::Database.configure_default!
  end
end
