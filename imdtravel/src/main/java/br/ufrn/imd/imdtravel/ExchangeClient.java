package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.math.BigDecimal;
import java.time.Duration;

@Component
public class ExchangeClient {

    public record ConvertResponse(BigDecimal rate, String asOf) {}

    private final RestClientFactory restClientFactory;
    private final String baseUrl;
    private final Duration convertTimeout;

    public ExchangeClient(
        RestClientFactory restClientFactory,
        @Value("${EXCHANGE_URL:http://localhost:8080}") String baseUrl,
        @Value("${CONVERT_TIMEOUT_MS:500}") long convertTimeoutMs
    ) {
        this.restClientFactory = restClientFactory;
        this.baseUrl = baseUrl;
        this.convertTimeout = Duration.ofMillis(convertTimeoutMs);
    }

    public ConvertResponse convert(String correlationId, Deadline deadline) {
        return restClientFactory.create(baseUrl, deadline.timeoutFor(convertTimeout)).get()
            .uri("/convert")
            .header(RequestLoggingFilter.CORRELATION_HEADER, correlationId)
            .retrieve()
            .body(ConvertResponse.class);
    }
}
