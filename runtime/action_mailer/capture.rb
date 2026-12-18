require "json"

module ActionMailer
  # Collect deliveries in memory instead of transmitting them.
  module CaptureMethod
    def self.deliver(message)
      ActionMailer::Base.deliveries.push(message)
      ActionMailer::DeliveryResult.success
    end
  end

  # The test runner's capture: append one JSON line per delivery to
  # `tmp/mail-capture.jsonl` without the body, which can carry reset tokens.
  module DeliveryLog
    # Spin-root relative; the harness reads the same file as `../tmp/...`.
    PATH = "tmp/mail-capture.jsonl"

    # append one JSON line and return a successful delivery result.
    #
    # @param message [Message] the built mail
    # @return [DeliveryResult] a successful result
    # @example one recorded line
    #   {"to":["user@example.com"],"from":null,"subject":"Welcome"}
    def self.deliver(message)
      Dir.mkdir("tmp") unless Dir.exist?("tmp")
      recipients = message.to
      line = {
        "to" => recipients.is_a?(Array) ? recipients : [ recipients ],
        "from" => message.from,
        "subject" => message.subject.to_s
      }
      File.open(PATH, "a") { |f| f.puts(JSON.generate(line)) }
      ActionMailer::DeliveryResult.success
    end
  end
end
