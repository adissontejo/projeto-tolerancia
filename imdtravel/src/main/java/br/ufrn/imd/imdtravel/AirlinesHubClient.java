package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.web.client.ResourceAccessException;

import java.math.BigDecimal;
import java.net.ConnectException;
import java.time.Duration;

@Component
public class AirlinesHubClient {

    public record FlightResponse(String flight, String day, BigDecimal priceUSD, int seatsAvailable) {}
    public record SellRequest(String flight, String day) {}
    public record SellResponse(String transactionId, int seatsRemaining) {}

    public static class SaleUnknownException extends RuntimeException {}

    private final RestClientFactory restClientFactory;
    private final String baseUrl;
    private final Duration flightTimeout;
    private final Duration sellTimeout;

    public AirlinesHubClient(
        RestClientFactory restClientFactory,
        @Value("${AIRLINESHUB_URL:http://localhost:8080}") String baseUrl,
        @Value("${FLIGHT_TIMEOUT_MS:800}") long flightTimeoutMs,
        @Value("${SELL_TIMEOUT_MS:1200}") long sellTimeoutMs
    ) {
        this.restClientFactory = restClientFactory;
        this.baseUrl = baseUrl;
        this.flightTimeout = Duration.ofMillis(flightTimeoutMs);
        this.sellTimeout = Duration.ofMillis(sellTimeoutMs);
    }

    public FlightResponse flight(String flight, String day, String correlationId, Deadline deadline) {
        return restClientFactory.create(baseUrl, deadline.timeoutFor(flightTimeout)).get()
            .uri("/flight?flight={flight}&day={day}", flight, day)
            .header(RequestLoggingFilter.CORRELATION_HEADER, correlationId)
            .retrieve()
            .body(FlightResponse.class);
    }

    public SellResponse sell(String flight, String day, String correlationId, Deadline deadline) {
        try {
            return restClientFactory.create(baseUrl, deadline.fullTimeoutFor(sellTimeout)).post()
                .uri("/sell")
                .header(RequestLoggingFilter.CORRELATION_HEADER, correlationId)
                .body(new SellRequest(flight, day))
                .retrieve()
                .body(SellResponse.class);
        } catch (ResourceAccessException e) {
            if (neverConnected(e)) {
                throw e;
            }
            throw new SaleUnknownException();
        }
    }

    private boolean neverConnected(Throwable e) {
        for (Throwable cause = e; cause != null; cause = cause.getCause()) {
            if (cause instanceof ConnectException) {
                return true;
            }
        }
        return false;
    }
}
