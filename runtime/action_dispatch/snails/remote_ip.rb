# The client IP behind reverse proxies: the dispatcher, the test request
# builders, and `Request.for` all calculate `remote_ip` here instead of
# trusting the socket peer or the first value a client supplied.
#
# The walk starts at the right end of `X-Forwarded-For` — the entry the
# nearest proxy observed — and stops at the first address that is not a
# trusted proxy. Entries to the left of that address may be client-supplied,
# so they never win. When every hop is trusted, the leftmost forwarded
# address stands; with no forwarded header at all, the peer address stands.
module ActionDispatch
  module RemoteIp
    # the proxy ranges trusted by default: the addresses an installation
    # guarantees are private or local, so they cannot be the ultimate
    # client in production. An app whose proxy sits outside these ranges
    # replaces the list with `trusted_proxies=`.
    TRUSTED_PROXIES = [
      "127.0.0.0/8",
      "::1",
      "fc00::/7",
      "10.0.0.0/8",
      "172.16.0.0/12",
      "192.168.0.0/16",
      "169.254.0.0/16",
      "fe80::/10"
    ].freeze

    # the trusted proxy ranges the dispatcher strips when it calculates
    # `remote_ip`. The default is TRUSTED_PROXIES.
    #
    # @return [Array<String>] the configured ranges, each an IP address or
    #   a CIDR range
    def self.trusted_proxies
      @trusted_proxies ||= TRUSTED_PROXIES
    end

    # replace the trusted proxy ranges. The assignment replaces the whole
    # list, defaults included: an app that trusts a public proxy range
    # names the private ranges it still needs alongside it. Every entry is
    # validated here, at boot wiring time, so a typo fails immediately
    # instead of quietly trusting nothing.
    #
    # @param proxies [Array<String>] IP addresses or CIDR ranges
    # @return [void]
    # @raise [ArgumentError] an entry is not an IP address or CIDR range
    # @example
    #   ActionDispatch::RemoteIp.trusted_proxies = ["203.0.113.0/24"]
    def self.trusted_proxies=(proxies)
      unless proxies.is_a?(Array)
        raise ArgumentError, "ActionDispatch::RemoteIp.trusted_proxies expects an Array of IP addresses or CIDR ranges"
      end
      validated = []
      proxies.each do |entry|
        text = entry.to_s
        if IpAddress.parse_range(text).nil?
          raise ArgumentError, "ActionDispatch::RemoteIp.trusted_proxies entry #{text.inspect} is not an IP address or CIDR range"
        end
        validated << text
      end
      @trusted_proxies = validated.freeze
    end

    # the client IP for one request: walk the forwarded chain from the
    # nearest proxy outward and stop at the first address that is not a
    # trusted proxy. Malformed entries — junk a client appended, or a CIDR
    # range smuggled into the header — are dropped before the walk, so
    # they cannot break the chain. A peer that is not an IP address at all
    # (a hostname, an empty string) is returned unchanged when nothing
    # valid stands ahead of it, which keeps the pre-proxy behavior for
    # non-IP transports.
    #
    # @param forwarded_for [String, nil] the raw `X-Forwarded-For` header
    #   value, or nil when the header is absent
    # @param remote_addr [String, nil] the socket peer the server saw
    # @param trusted_proxies [Array<String>] IP addresses or CIDR ranges
    #   treated as proxies whose forwarded entries may be believed
    # @return [String] the client IP, spelled as it arrived
    # @example
    #   ActionDispatch::RemoteIp.calculate("198.51.100.7, 10.0.0.2", "10.0.0.9", ActionDispatch::RemoteIp.trusted_proxies)
    #   # => "198.51.100.7"
    def self.calculate(forwarded_for, remote_addr, trusted_proxies)
      ranges = []
      trusted_proxies.each do |entry|
        range = IpAddress.parse_range(entry.to_s)
        ranges << range unless range.nil?
      end

      entries = []
      forwarded_for.to_s.split(",").each do |part|
        raw = part.strip
        parsed = IpAddress.parse_address(raw)
        entries << [raw, parsed] unless parsed.nil?
      end

      peer_raw = remote_addr.to_s.strip
      peer = IpAddress.parse_address(peer_raw)

      index = entries.length - 1
      while index >= 0
        return entries[index][0] unless trusted?(entries[index][1], ranges)
        index -= 1
      end
      return peer_raw unless trusted?(peer, ranges)
      return entries[0][0] unless entries.empty?

      peer_raw
    end

    def self.trusted?(parsed, ranges)
      return false if parsed.nil?

      ranges.each do |range|
        return true if covers?(parsed, range)
      end
      false
    end

    def self.covers?(parsed, range)
      family, groups = parsed
      range_family, range_groups, prefix = range
      return false unless family == range_family

      if family == 4
        return true if prefix == 0

        shift = 32 - prefix
        return (IpAddress.ipv4_int(groups) >> shift) == (IpAddress.ipv4_int(range_groups) >> shift)
      end

      full_groups = 0
      remainder = prefix
      while remainder >= 16
        full_groups += 1
        remainder -= 16
      end
      index = 0
      while index < full_groups
        return false unless groups[index] == range_groups[index]
        index += 1
      end
      if remainder > 0
        mask = (0xffff << (16 - remainder)) & 0xffff
        return (groups[full_groups] & mask) == (range_groups[full_groups] & mask)
      end
      true
    end

    def self.parse_range(text)
      IpAddress.parse_range(text)
    end

    def self.parse_address(text)
      IpAddress.parse_address(text)
    end

    private_class_method :trusted?, :covers?, :parse_range, :parse_address
  end
end
