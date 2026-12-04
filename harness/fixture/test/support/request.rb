# Tep::Request builder shared by the fixture cases. The fields mirror the
# per-file builders it replaces; the ActionDispatch request keeps its own
# helper in request_headers_test.
module TestRequest
  def build_request(verb = "GET", path = "/", query = nil, content_type = nil, body = nil)
    request = Tep::Request.new
    request.verb = verb
    request.path = path
    request.raw_path = query.nil? || query.empty? ? path : path + "?" + query
    request.raw_query = query unless query.nil?
    request.remote_host = +"127.0.0.1"
    unless content_type.nil?
      request.req_headers["content-type"] = content_type
    end
    unless body.nil?
      request.raw_body = body
      request.req_headers["content-length"] = body.bytesize.to_s
      request.parse_body_params
    end
    request
  end
end
