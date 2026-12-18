require_relative "test_helper"
require_relative "harness_runner"

module DeliveryEventProviderSuccess
  def self.deliver(message)
    ActionMailer::DeliveryResult.success
  end
end

module DeliveryEventProviderRejected
  def self.deliver(message)
    ActionMailer::DeliveryResult.rejected(provider: "mailjet", status: 429)
  end
end

module DeliveryEventProviderFailed
  def self.deliver(message)
    begin
      raise "connect refused"
    rescue StandardError => failure
      ActionMailer::DeliveryResult.failed(provider: "mailjet", exception: failure)
    end
  end
end

module DeliveryEventProviderDisabled
  def self.deliver(message)
    ActionMailer::DeliveryResult.disabled(provider: "mailjet")
  end
end

module DeliveryEventProviderLegacy
  def self.deliver(message)
    message
  end
end

# The delivery result contract: a provider returns a DeliveryResult, the
# framework records the one standard mail event for a failure or disabled
# outcome on both the inline and queued paths, and nothing is recorded on
# success or capture.
class MailDeliveryEventsTest < TestBase
  def setup
    Snails.env = "test"
    @capture = RecordCapture.new
    Snails.logger.output = CapturedLog.new
    Snails.logger.formatter = MessageOnlyFormatter.new
    Snails.logger.transport = nil
    Snails.logger.flush
    Snails.logger.transport = @capture
    Snails.logger.level = :info
    ActiveJob::EXECUTORS.clear
    ActiveJob::ProcessQueue::PENDING.clear
    ActiveJob.queue_adapter = ActiveJob::ProcessQueue
    ActionMailer::Base.deliveries.clear
  end

  def new_message
    ActionMailer::Message.new({ to: "user@example.com", subject: "s", body: "b" })
  end

  def event_records(name)
    Snails.logger.flush
    matched = []
    @capture.records.each do |record|
      matched << record if record.event == name
    end
    matched
  end

  # A successful provider result returns the message and records no mail event.
  def test_success_records_no_mail_event
    ActionMailer::Base.delivery_method = DeliveryEventProviderSuccess
    message = new_message
    result = message.deliver_now
    assert_equal message, result
    assert_equal 0, event_records("mail.failed").length
    assert_equal 0, event_records("mail.disabled").length
  end

  # A provider-rejected send records one mail.failed error with the provider,
  # the reason, and the HTTP status, and deliver_now still returns the message.
  def test_rejected_result_records_mail_failed_with_status
    ActionMailer::Base.delivery_method = DeliveryEventProviderRejected
    message = new_message
    result = message.deliver_now
    assert_equal message, result

    events = event_records("mail.failed")
    assert_equal 1, events.length
    record = events[0]
    assert_equal :error, record.severity
    assert_equal "mailjet", record.fields["mail.provider"]
    assert_equal "provider_rejected", record.fields["mail.reason"]
    assert_equal 429, record.fields["mail.status"]
    assert_equal nil, record.exception_type
  end

  # A delivery exception carried by the result records one mail.failed error
  # with exception fields and no HTTP status.
  def test_failed_result_records_mail_failed_with_exception
    ActionMailer::Base.delivery_method = DeliveryEventProviderFailed
    result = new_message.deliver_now
    assert_equal "s", result.subject

    events = event_records("mail.failed")
    assert_equal 1, events.length
    record = events[0]
    assert_equal :error, record.severity
    assert_equal "mailjet", record.fields["mail.provider"]
    assert_equal "delivery_error", record.fields["mail.reason"]
    assert_equal false, record.fields.key?("mail.status")
    assert_equal "RuntimeError", record.exception_type
    assert_equal "connect refused", record.exception_message
  end

  # A missing-credentials result records mail.disabled with the fixed reason.
  def test_disabled_result_records_mail_disabled
    ActionMailer::Base.delivery_method = DeliveryEventProviderDisabled
    new_message.deliver_now

    events = event_records("mail.disabled")
    assert_equal 1, events.length
    record = events[0]
    assert_equal :error, record.severity
    assert_equal "mailjet", record.fields["mail.provider"]
    assert_equal "missing_credentials", record.fields["mail.reason"]
    assert_equal 0, event_records("mail.failed").length
  end

  # The queued delivery path shares the same boundary: draining the job
  # records one mail.failed, completes the job, and does not record job.failed.
  def test_deliver_later_records_mail_failed_once_without_failing_the_job
    Snails.env = "development"
    ActionMailer::Base.delivery_method = DeliveryEventProviderRejected
    ActiveJob.register_executor
    message = new_message
    result = message.deliver_later
    assert_equal message, result
    assert_equal 1, ActiveJob::ProcessQueue.pending_count

    assert_equal 1, ActiveJob::ProcessQueue.drain
    events = event_records("mail.failed")
    assert_equal 1, events.length
    assert_equal 429, events[0].fields["mail.status"]
    assert_equal 0, event_records("job.failed").length
    assert_equal 1, event_records("job.finished").length
  end

  # Capture keeps collecting into deliveries and recording no mail event.
  def test_capture_records_no_mail_event
    ActionMailer::Base.delivery_method = ActionMailer::CaptureMethod
    message = new_message
    result = message.deliver_now
    assert_equal message, result
    assert_equal 1, ActionMailer::Base.deliveries.length
    assert_equal 0, event_records("mail.failed").length
    assert_equal 0, event_records("mail.disabled").length
  end

  # A provider that still returns the old message instead of a DeliveryResult
  # is refused at the delivery boundary instead of being treated as a success.
  def test_provider_returning_a_message_is_rejected
    ActionMailer::Base.delivery_method = DeliveryEventProviderLegacy
    error = rescue_error { new_message.deliver_now }
    assert_equal true, error.is_a?(TypeError)
    assert_equal true, error.message.include?("ActionMailer::DeliveryResult")
  end

  # Result factories refuse a missing provider name at the factory boundary;
  # the typed keyword parameters refuse wrong types at the call boundary.
  def test_delivery_result_factories_validate_their_inputs
    provider_error = rescue_error { ActionMailer::DeliveryResult.rejected(provider: "", status: 500) }
    assert_equal true, provider_error.is_a?(ArgumentError), "empty provider must raise ArgumentError"

    status_error = rescue_error { ActionMailer::DeliveryResult.rejected(provider: "mailjet", status: "500") }
    assert_equal true, status_error.is_a?(TypeError), "non-integer status must be refused"

    exception_error = rescue_error { ActionMailer::DeliveryResult.failed(provider: "mailjet", exception: nil) }
    assert_equal true, exception_error.is_a?(ArgumentError), "non-exception failure must be refused"
  end

  def rescue_error
    yield
    nil
  rescue StandardError => error
    error
  end
end

FixtureRunner.run(MailDeliveryEventsTest, [
  "test_success_records_no_mail_event",
  "test_rejected_result_records_mail_failed_with_status",
  "test_failed_result_records_mail_failed_with_exception",
  "test_disabled_result_records_mail_disabled",
  "test_deliver_later_records_mail_failed_once_without_failing_the_job",
  "test_capture_records_no_mail_event",
  "test_provider_returning_a_message_is_rejected",
  "test_delivery_result_factories_validate_their_inputs"
])
