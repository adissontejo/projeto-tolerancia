package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClientException;
import org.springframework.web.client.RestClientResponseException;

import java.math.BigDecimal;
import java.time.Duration;
import java.util.List;

@Component
public class ExchangeClient {

    public record ConvertResponse(BigDecimal rate, String asOf) {}

    public static class InvalidRateException extends RuntimeException {}

    public record Result(ConvertResponse conversion, List<String> degradations) {}

    private final RestClientFactory restClientFactory;
    private final String baseUrl;
    private final Duration convertTimeout;
    private final DependencyCircuitBreaker breakers;
    private final FallbackCache cache;

    public ExchangeClient(
        RestClientFactory restClientFactory,
        FallbackCache cache,
        DependencyCircuitBreaker breakers,
        @Value("${EXCHANGE_URL:http://localhost:8080}") String baseUrl,
        @Value("${CONVERT_TIMEOUT_MS:500}") long convertTimeoutMs
    ) {
        this.restClientFactory = restClientFactory;
        this.cache = cache;
        this.breakers = breakers;
        this.baseUrl = baseUrl;
        this.convertTimeout = Duration.ofMillis(convertTimeoutMs);
    }

    public Result convert(String correlationId, Deadline deadline) {
        try {
            ConvertResponse response = breakers.exchange().execute(() -> {
                ConvertResponse result = restClientFactory.create(baseUrl, deadline.timeoutFor(convertTimeout)).get()
                    .uri("/convert")
                    .header(RequestLoggingFilter.CORRELATION_HEADER, correlationId)
                    .retrieve()
                    .body(ConvertResponse.class);

                validateRate(result);

                return result;
            }, this::isDependencyFailure);

            cache.saveRate(new FallbackCache.RateValue(response.rate(), response.asOf()));

            return new Result(response, List.of());
        } catch (RuntimeException e) {
            if (!isFallbackFailure(e)) {
                throw e;
            }

            FallbackCache.CachedValue<FallbackCache.RateValue> cached = cache.getRate();

            if (cached == null) {
                throw new InvalidRateException();
            }

            return new Result(
                new ConvertResponse(cached.value().rate(), cached.value().asOf()),
                List.of("rate-cached")
            );
        }
    }

    private void validateRate(ConvertResponse response) {
        if (
            response == null || response.rate() == null
            || response.rate().compareTo(BigDecimal.valueOf(5)) < 0
            || response.rate().compareTo(BigDecimal.valueOf(6)) > 0
        ) {
            throw new InvalidRateException();
        }
    }

    private boolean isDependencyFailure(Throwable e) {
        if (e instanceof RestClientResponseException responseException) {
            return responseException.getStatusCode().is5xxServerError();
        }

        return (
            e instanceof RestClientException
            || e instanceof InvalidRateException
            || e instanceof Deadline.ExceededException
        );
    }

    private boolean isFallbackFailure(Throwable e) {
        return (
            e instanceof DependencyCircuitBreaker.CircuitOpenException
            || isDependencyFailure(e)
        );
    }
}
