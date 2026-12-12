# Blocked addresses for `ActionDispatch::RateLimit`: declaration,
# parsing, and matching for exact addresses and CIDR ranges. Parsing
# lives in `IpAddress`, shared with `RemoteIp`.
module ActionDispatch
  module RateLimit
    module IpBlocklist
      RANGES = []

      # Declare one blocked address or CIDR range. Declarations are
      # validated here, at boot wiring time, so a typo fails immediately
      # instead of quietly never matching.
      #
      # @param address [String] an exact address or CIDR range to reject
      # @return [void]
      # @raise [ArgumentError] the address or prefix is invalid
      def self.add(address)
        range = IpAddress.parse_range(normalize_ip(address))
        if range.nil?
          raise ArgumentError, "ActionDispatch::RateLimit.blocklist_ip entry #{address.inspect} is not an IP address or CIDR range"
        end

        RANGES << range
      end

      # Whether an address falls in any declared range.
      def self.blocked?(ip_text)
        text = normalize_ip(ip_text)
        return false if text.empty?

        RANGES.each do |range|
          return true if range_matches?(range, text)
        end
        false
      end

      def self.normalize_ip(text)
        value = text.to_s.strip.downcase
        value = value.sub("::ffff:", "") if value.start_with?("::ffff:")
        value
      end

      def self.range_matches?(range, ip_text)
        parsed = IpAddress.parse_address(normalize_ip(ip_text))
        return false if parsed.nil?

        family = range[0]
        return false unless parsed[0] == family

        if family == 4
          prefix = range[2]
          return true if prefix == 0

          shift = 32 - prefix
          return (IpAddress.ipv4_int(parsed[1]) >> shift) == (IpAddress.ipv4_int(range[1]) >> shift)
        end

        prefix = range[2]
        groups = parsed[1]
        range_groups = range[1]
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
      private_class_method :normalize_ip, :range_matches?
    end
  end
end
