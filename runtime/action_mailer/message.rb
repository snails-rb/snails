module ActionMailer
  # One built mail: the header values and the delivery entry points.
  class Message
    def initialize(opts)
      @to = opts[:to]
      @from = opts[:from]
      @replyto = opts[:replyto]
      @subject = opts[:subject]
      @body = opts[:body]
    end

    def to
      @to
    end

    def from
      @from
    end

    def replyto
      @replyto
    end

    def subject
      @subject
    end

    def body
      @body
    end

    # deliver through the registered method, record the standard mail event
    # when the result is a failure or disabled state, and return the message.
    # A delivery failure is data, not an exception: the caller does not catch
    # it, and both sync and queued deliveries report it the same way.
    #
    # The seam name is `deliver`: every same-name method in the program must
    # fit this signature.
    #
    # @return [Message] the delivered message
    # @raise [TypeError] the provider returned something other than a DeliveryResult
    # @raise [RuntimeError] no delivery method is registered
    def deliver_now
      result = ActionMailer::Base.delivery_method.deliver(self)
      if !result.is_a?(ActionMailer::DeliveryResult)
        raise TypeError, "delivery method deliver must return an ActionMailer::DeliveryResult, got " + result.class.name
      end

      report_delivery_result(result)
      self
    end

    # queue the delivery outside test mode and return the message. Test mode
    # stays inline so `DeliveryLog` / `assert_emails` see the line immediately;
    # with no executor, ActiveJob runs it at the call site.
    #
    # @return [Message] this message
    def deliver_later
      if Snails.env.test?
        deliver_now
      else
        ActiveJob.enqueue(ActionMailer::DeliveryJob, delivery_payload)
        self
      end
    end

    # The string-keyed payload a database-backed queue carries.
    def delivery_payload
      {
        "to" => @to,
        "from" => @from,
        "replyto" => @replyto,
        "subject" => @subject,
        "body" => @body
      }
    end

    # Turn the provider's failure or disabled outcome into the one standard
    # event for it. The provider owns classification; the framework owns the
    # record, its fields, and the rule that the provider does not log it.
    def report_delivery_result(result)
      if result.rejected?
        Snails.logger.error(
          "mail delivery rejected by provider",
          event: "mail.failed",
          fields: {
            "mail.provider" => result.provider,
            "mail.reason" => result.reason,
            "mail.status" => result.status
          }
        )
      elsif result.failed?
        Snails.logger.error(
          "mail delivery failed",
          event: "mail.failed",
          fields: {
            "mail.provider" => result.provider,
            "mail.reason" => result.reason
          },
          exception: result.exception
        )
      elsif result.disabled?
        Snails.logger.error(
          "mail delivery disabled: credentials are missing",
          event: "mail.disabled",
          fields: {
            "mail.provider" => result.provider,
            "mail.reason" => result.reason
          }
        )
      end
    end

    private :delivery_payload, :report_delivery_result
  end
end
