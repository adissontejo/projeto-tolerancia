package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClientException;
import org.springframework.web.client.RestClientResponseException;

import java.time.Duration;

@Component
public class FidelityClient {

    public record BonusRequest(String user, long bonus) {}

    private final RestClientFactory restClientFactory;
    private final String baseUrl;
    private final Duration bonusTimeout;
    private final DependencyCircuitBreaker breakers;

    public FidelityClient(
        RestClientFactory restClientFactory,
        DependencyCircuitBreaker breakers,
        @Value("${FIDELITY_URL:http://localhost:8080}") String baseUrl,
        @Value("${BONUS_TIMEOUT_MS:500}") long bonusTimeoutMs
    ) {
        this.restClientFactory = restClientFactory;
        this.breakers = breakers;
        this.baseUrl = baseUrl;
        this.bonusTimeout = Duration.ofMillis(bonusTimeoutMs);
    }

    public void bonus(String user, long bonus, String correlationId, Deadline deadline) {
        breakers.fidelity().execute(() ->
            restClientFactory.create(baseUrl, deadline.timeoutFor(bonusTimeout)).post()
                .uri("/bonus")
                .header(RequestLoggingFilter.CORRELATION_HEADER, correlationId)
                .body(new BonusRequest(user, bonus))
                .retrieve()
                .toBodilessEntity(),
            this::isDependencyFailure
        );
    }

    private boolean isDependencyFailure(Throwable e) {
        if (e instanceof RestClientResponseException responseException) {
            return responseException.getStatusCode().is5xxServerError();
        }

        return e instanceof RestClientException || e instanceof Deadline.ExceededException;
    }
}
