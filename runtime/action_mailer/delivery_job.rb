module ActionMailer
  # The queue half of deliver_later: rebuilds the message and delivers it.
  class DeliveryJob < ActiveJob::Base
    # rebuild the message from the serialized payload and deliver it through
    # `deliver_now`, so a queued send records the same `mail.failed` or
    # `mail.disabled` event as an inline send. A failed delivery result does
    # not fail the job; the mail event is its record.
    #
    # @param data [Hash{String => untyped}] the delivery payload
    # @return [void]
    # @raise [RuntimeError] no delivery method is registered
    def self.perform(data)
      message = Message.new({
        to: data["to"],
        from: data["from"],
        replyto: data["replyto"],
        subject: data["subject"],
        body: data["body"]
      })
      message.deliver_now
    end
  end
end
