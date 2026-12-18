module ActionMailer
  # The outcome of one delivery attempt, returned by a registered delivery
  # method's `deliver(message)`. The framework reports a rejected, failed, or
  # disabled result as the standard `mail.failed` or `mail.disabled` event; a
  # provider returns the result and must not log those events itself.
  class DeliveryResult
    # A delivery that succeeded or was intentionally captured without sending.
    #
    # @return [DeliveryResult] a successful result
    def self.success
      new(:success, nil, nil, nil, nil)
    end

    # The provider refused the send with a non-2xx response. `status` is the
    # HTTP status the provider returned.
    #
    # @param provider [String] the provider name logged as `mail.provider`
    # @param status [Integer] the provider's HTTP status code
    # @return [DeliveryResult] a provider-rejected result
    # @raise [ArgumentError] provider is empty
    def self.rejected(provider:, status:)
      validate_provider(provider)
      new(:rejected, provider, "provider_rejected", status, nil)
    end

    # Delivery raised an exception. The exception is attached to the
    # `mail.failed` record, so the provider must not rescue and log it itself.
    #
    # @param provider [String] the provider name logged as `mail.provider`
    # @param exception [Exception] the failure that stopped delivery
    # @return [DeliveryResult] a delivery-error result
    # @raise [ArgumentError] provider is empty or exception is not an Exception
    def self.failed(provider:, exception:)
      validate_provider(provider)
      validate_exception(exception)
      new(:failed, provider, "delivery_error", nil, exception)
    end

    # Sending is enabled but required credentials are missing, so nothing was
    # sent. The framework records `mail.disabled` for this result.
    #
    # @param provider [String] the provider name logged as `mail.provider`
    # @return [DeliveryResult] a disabled result
    # @raise [ArgumentError] provider is empty
    def self.disabled(provider:)
      validate_provider(provider)
      new(:disabled, provider, "missing_credentials", nil, nil)
    end

    # Build a result through one of the outcome factories. Validation stays
    # with the factories because the framework turns their fields directly
    # into event fields.
    def initialize(outcome, provider, reason, status, exception)
      @outcome = outcome
      @provider = provider
      @reason = reason
      @status = status
      @exception = exception
    end

    # the outcome name.
    #
    # @return [Symbol] one of `:success`, `:rejected`, `:failed`, `:disabled`
    def outcome
      @outcome
    end

    # the provider name, nil on success.
    #
    # @return [String, nil]
    def provider
      @provider
    end

    # the standard reason code, nil on success.
    #
    # @return [String, nil] `provider_rejected`, `delivery_error`, or `missing_credentials`
    def reason
      @reason
    end

    # the provider HTTP status on a rejection.
    #
    # @return [Integer, nil]
    def status
      @status
    end

    # the exception attached to a delivery error.
    #
    # @return [Exception, nil]
    def exception
      @exception
    end

    # whether the delivery succeeded or was intentionally captured.
    #
    # @return [Boolean]
    def success?
      @outcome == :success
    end

    # whether the provider refused the send.
    #
    # @return [Boolean]
    def rejected?
      @outcome == :rejected
    end

    # whether delivery raised an exception.
    #
    # @return [Boolean]
    def failed?
      @outcome == :failed
    end

    # whether sending is enabled without credentials.
    #
    # @return [Boolean]
    def disabled?
      @outcome == :disabled
    end

    # A provider name becomes `mail.provider`, which the event schema requires.
    # Reject a missing or blank name at the result's entry point.
    def self.validate_provider(provider)
      if !provider.is_a?(String) || provider.empty?
        raise ArgumentError, "DeliveryResult expects a non-empty provider String"
      end
    end

    # The typed keyword parameter refuses a non-Exception value at the call
    # boundary; this guard also catches a nil passed as an untyped value.
    def self.validate_exception(exception)
      if !exception.is_a?(Exception)
        raise ArgumentError, "DeliveryResult.failed expects an Exception, got " + exception.class.name
      end
    end

    private_class_method :new, :validate_provider, :validate_exception
  end
end
