package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.math.BigDecimal;
import java.time.Duration;
import java.time.Instant;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;

@Component
public class FallbackCache {

    public record RateValue(BigDecimal rate, String asOf) {}

    public record CachedValue<T>(T value, Instant cachedAt) {
        public long ageMs() {
            return Duration.between(cachedAt, Instant.now()).toMillis();
        }

        public boolean isValid(Duration maxAge) {
            return ageMs() <= maxAge.toMillis();
        }
    }

    private final Duration rateMaxAge;
    private final Duration flightMaxAge;
    private volatile CachedValue<RateValue> rate;
    private final Map<String, CachedValue<BigDecimal>> prices = new ConcurrentHashMap<>();

    public FallbackCache(
        @Value("${RATE_CACHE_MAX_AGE_MS:30000}") long rateMaxAgeMs,
        @Value("${FLIGHT_CACHE_MAX_AGE_MS:300000}") long flightMaxAgeMs
    ) {
        this.rateMaxAge = Duration.ofMillis(rateMaxAgeMs);
        this.flightMaxAge = Duration.ofMillis(flightMaxAgeMs);
    }

    public void saveRate(RateValue value) {
        rate = new CachedValue<>(value, Instant.now());
    }

    public CachedValue<RateValue> getRate() {
        CachedValue<RateValue> cached = rate;
        return cached != null && cached.isValid(rateMaxAge) ? cached : null;
    }

    public void savePrice(String flight, String day, BigDecimal price) {
        prices.put(key(flight, day), new CachedValue<>(price, Instant.now()));
    }

    public CachedValue<BigDecimal> getPrice(String flight, String day) {
        CachedValue<BigDecimal> cached = prices.get(key(flight, day));
        return cached != null && cached.isValid(flightMaxAge) ? cached : null;
    }

    public Map<String, Long> ages() {
        Map<String, Long> result = new ConcurrentHashMap<>();
        CachedValue<RateValue> cachedRate = rate;

        if (cachedRate != null) {
            result.put("rate", cachedRate.ageMs());
        }

        prices.forEach((key, value) -> result.put("flight:" + key, value.ageMs()));
        return result;
    }

    private String key(String flight, String day) {
        return flight + ":" + day;
    }
}
