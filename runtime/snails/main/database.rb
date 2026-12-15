# Process entry — database configuration shared by the server and worker
# entries. Loaded by `runtime/snails/main.rb` before `main/server.rb`, and
# by `runtime/boot/worker.rb` before `main/worker.rb`.
module Snails
  module Main
    # configure the process-wide `Sqlx::Database` from the app's
    # `config/database.rb`. Adapter-neutral: the selected backend reads its own
    # source. No DDL here; schema is applied by an explicit step (the gate's
    # schema load, or the app's own script).
    #
    # @return [void]
    def self.configure_database!
      Sqlx::Database.configure_default!
    end
  end
end
