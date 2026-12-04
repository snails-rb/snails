module ActionController
  module RateLimiter
    def self.exceeded?(key, within, to)
      Snails.cache.increment(key, expires_in: within) > to
    end
  end
end
