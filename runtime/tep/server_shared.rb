# The HTTP answers and the one process record every server shares. Both write
# paths spell a status line from `reason` and send a 204 head through
# `write_no_content`, the body drains map their outcome through
# `body_error_status`/`body_error_message`, and every server process leaves one
# `process.started` record via `log_process_started`.
module Tep
  # the reason phrase for a status line. Codes this server spells out answer
  # their phrase; any other code answers "OK".
  #
  # @param status [Integer] the response status code
  # @return [String] the reason phrase, "OK" when the code is not listed
  def self.reason(status)
    if status == 200; return "OK"; end
    if status == 201; return "Created"; end
    if status == 204; return "No Content"; end
    if status == 301; return "Moved Permanently"; end
    if status == 302; return "Found"; end
    if status == 304; return "Not Modified"; end
    if status == 400; return "Bad Request"; end
    if status == 401; return "Unauthorized"; end
    if status == 403; return "Forbidden"; end
    if status == 404; return "Not Found"; end
    if status == 408; return "Request Timeout"; end
    if status == 413; return "Payload Too Large"; end
    if status == 500; return "Internal Server Error"; end
    "OK"
  end

  # Unlike HEAD, a 204 ends after the headers without a body length.
  # Handle it before either server starts a stream or sends a file.
  #
  # Not app API: the two server write paths are the callers.
  #
  # @api internal
  # @param client [Integer] the client fd
  # @param req [Tep::Request] the parsed request
  # @param res [Tep::Response] the response to send
  # @param keep_alive [Boolean] whether the connection stays open after
  #   this response
  # @return [Boolean] true when a 204 head was written, false otherwise
  def self.write_no_content(client, req, res, keep_alive)
    return false unless res.status == 204

    head = req.http_version + " " + res.status.to_s + " " + reason(res.status) + "\r\n"
    res.headers.each do |k, v|
      next if k.downcase == "content-length" || k.downcase == "transfer-encoding"
      head << k + ": " + v + "\r\n"
    end
    res.set_cookies.each do |line|
      head << "Set-Cookie: " + line + "\r\n"
    end
    if keep_alive
      head << "Connection: keep-alive\r\n\r\n"
    else
      head << "Connection: close\r\n\r\n"
    end
    Sock.sphttp_write_str(client, head)
    true
  end

  # the response status for a body drain outcome the server must answer. `:ok`
  # never reaches here.
  #
  # @param outcome [Symbol] :too_large, :timeout, or :incomplete
  # @return [Integer] 413, 408, or 400
  def self.body_error_status(outcome)
    return 413 if outcome == :too_large
    return 408 if outcome == :timeout
    400
  end

  # the one-line client message that pairs with `body_error_status`.
  #
  # @param outcome [Symbol] :too_large, :timeout, or :incomplete
  # @return [String] the message for the response body
  def self.body_error_message(outcome)
    return "request body too large" if outcome == :too_large
    return "request body timed out" if outcome == :timeout
    "incomplete request body"
  end

  # the one `process.started` record each server process leaves after any
  # prefork. The record carries the listener and backend fields plus the
  # protocol announcement; the app, environment, pid, and core version
  # ride as resource attributes, so the local line stays short.
  #
  # @param port [Integer] the listening port
  # @param workers [Integer] the prefork process count
  # @return [void]
  def self.log_process_started(port, workers)
    worker_concurrency = ActiveJob::Launcher.concurrency
    Snails.logger.info(
      "process " + Tep.display_name + " started on port " + port.to_s,
      event: "process.started",
      fields: {
        "snails.role" => "server",
        "snails.port" => port,
        "snails.workers" => workers,
        "snails.queue_adapter" => ActiveJob.queue_adapter.to_s,
        "snails.worker_concurrency" => worker_concurrency,
        "snails.db_adapter" => Sqlx.adapter_name
      }.merge(Snails::OTLP::Protocol.fields)
    )
  end
end
