package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.ExceptionHandler;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestAttribute;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.client.HttpClientErrorException;
import org.springframework.web.client.RestClientException;

import java.io.IOException;
import java.math.BigDecimal;
import java.math.RoundingMode;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.Semaphore;

@RestController
public class IMDTravelController {

    public record BuyTicketRequest(String flight, String day, String user) {}
    public record BuyTicketResponse(String transactionId, String flight, String day, String user, BigDecimal valueUSD, BigDecimal valueBRL, BigDecimal rate, String rateAsOf, long bonus, boolean degraded, List<String> degradations) {}
    private final Instant startedAt = Instant.now();
    private final AirlinesHubClient airlinesHub;
    private final ExchangeClient exchange;
    private final FidelityClient fidelity;
    private final BonusQueue bonusQueue;
    private final SalesLog salesLog;
    private final Duration buyDeadline;
    private final DependencyCircuitBreaker breakers;
    private final FallbackCache cache;
    private final Semaphore inFlight;

    public IMDTravelController(
        AirlinesHubClient airlinesHub,
        ExchangeClient exchange,
        FidelityClient fidelity,
        BonusQueue bonusQueue,
        SalesLog salesLog,
        DependencyCircuitBreaker breakers,
        FallbackCache cache,
        @Value("${BUY_DEADLINE_MS:4500}") long buyDeadlineMs,
        @Value("${MAX_IN_FLIGHT:20}") int maxInFlight
    ) {
        this.airlinesHub = airlinesHub;
        this.exchange = exchange;
        this.fidelity = fidelity;
        this.bonusQueue = bonusQueue;
        this.salesLog = salesLog;
        this.breakers = breakers;
        this.cache = cache;
        this.buyDeadline = Duration.ofMillis(buyDeadlineMs);
        this.inFlight = new Semaphore(maxInFlight);
    }

    @GetMapping("/health")
    public ResponseEntity<Map<String, Object>> health() {
        long uptimeS = Duration.between(startedAt, Instant.now()).getSeconds();
        boolean salesWritable = salesLog.isWritable();

        Map<String, Object> body = new LinkedHashMap<>();
        body.put("status", salesWritable ? "ok" : "down");
        body.put("uptimeS", uptimeS);
        body.put("salesWritable", salesWritable);

        HttpStatus status = salesWritable ? HttpStatus.OK : HttpStatus.SERVICE_UNAVAILABLE;
        return ResponseEntity.status(status).body(body);
    }

    @GetMapping("/status")
    public Map<String, Object> status() {
        Map<String, Object> body = new LinkedHashMap<>();
        body.put("breakers", breakers.states());
        body.put("cacheAgesMs", cache.ages());
        body.put("inFlight", inFlight.getQueueLength());
        body.put("availableSlots", inFlight.availablePermits());
        body.put("bonusQueueSize", bonusQueue.size());
        return body;
    }

    @PostMapping("/buyTicket")
    public ResponseEntity<?> buyTicket(
        @RequestBody BuyTicketRequest request,
        @RequestAttribute(RequestLoggingFilter.CORRELATION_HEADER) String correlationId
    ) throws IOException {
        if (!inFlight.tryAcquire()) {
            return ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE)
                .header(HttpHeaders.RETRY_AFTER, "2")
                .body(Map.of("error", "too-many-requests"));
        }

        try {
            if (!bonusQueue.reserve()) {
                return ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE)
                    .header(HttpHeaders.RETRY_AFTER, "2")
                    .body(Map.of("error", "bonus-queue-full"));
            }

            try {
                return executePurchase(request, correlationId);
            } finally {
                bonusQueue.release();
            }
        } finally {
            inFlight.release();
        }
    }

    private ResponseEntity<?> executePurchase(BuyTicketRequest request, String correlationId) throws IOException {
        long start = System.nanoTime();
        Deadline deadline = Deadline.after(buyDeadline);

        if (request.flight() == null || request.day() == null || request.day().isBlank()
            || request.user() == null || request.user().isBlank()) {
            return ResponseEntity.badRequest().body(Map.of("error", "invalid-request"));
        }

        List<String> degradations = new ArrayList<>();

        AirlinesHubClient.FlightResult flightResult = airlinesHub.flight(
            request.flight(), request.day(), correlationId, deadline
        );
        degradations.addAll(flightResult.degradations());

        ExchangeClient.Result conversionResult = exchange.convert(correlationId, deadline);
        degradations.addAll(conversionResult.degradations());

        AirlinesHubClient.SellResponse sale;
        try {
            sale = airlinesHub.sell(request.flight(), request.day(), correlationId, deadline);
        } catch (AirlinesHubClient.SaleUnknownException e) {
            salesLog.appendUncertain(new SalesLog.UncertainSale(correlationId, request.flight(), request.day(),
                request.user(), Instant.now().toString()));

            degradations.add("sale-unknown");

            BigDecimal valueBRL = flightResult.flight().priceUSD()
                .multiply(conversionResult.conversion().rate())
                .setScale(2, RoundingMode.HALF_UP);

            return ResponseEntity.ok(new BuyTicketResponse(null, request.flight(), request.day(), request.user(),
                flightResult.flight().priceUSD(), valueBRL, conversionResult.conversion().rate(),
                conversionResult.conversion().asOf(), 0, true, degradations));
        }

        long bonus = flightResult.flight().priceUSD().longValue();

        if (!creditBonusNow(request.user(), bonus, correlationId, deadline)) {
            try {
                bonusQueue.add(new BonusQueue.PendingBonus(correlationId, request.user(), bonus));
            } catch (IOException e) {
                JsonLogger.log(correlationId, "bonus.fila.erro", 0, Map.of("user", request.user(), "bonus", bonus));
            }
            degradations.add("bonus-pending");
        }

        BigDecimal valueBRL = flightResult.flight().priceUSD()
            .multiply(conversionResult.conversion().rate())
            .setScale(2, RoundingMode.HALF_UP);

        salesLog.append(new SalesLog.Sale(correlationId, sale.transactionId(), request.flight(), request.day(),
            request.user(), flightResult.flight().priceUSD(), valueBRL, Instant.now().toString()));

        Map<String, Object> saleInfo = new LinkedHashMap<>();
        saleInfo.put("transactionId", sale.transactionId());
        saleInfo.put("flight", request.flight());
        saleInfo.put("day", request.day());
        saleInfo.put("user", request.user());
        saleInfo.put("valueBRL", valueBRL);
        JsonLogger.log(correlationId, "venda.registrada", (System.nanoTime() - start) / 1_000_000, saleInfo);

        return ResponseEntity.status(HttpStatus.CREATED).body(new BuyTicketResponse(sale.transactionId(),
            request.flight(), request.day(), request.user(), flightResult.flight().priceUSD(), valueBRL,
            conversionResult.conversion().rate(), conversionResult.conversion().asOf(), bonus,
            !degradations.isEmpty(), degradations));
    }

    private boolean creditBonusNow(String user, long bonus, String correlationId, Deadline deadline) {
        try {
            fidelity.bonus(user, bonus, correlationId, deadline);
            return true;
        } catch (RuntimeException e) {
            return false;
        }
    }

    @GetMapping("/sales")
    public List<SalesLog.Sale> sales() throws IOException {
        return salesLog.findAll();
    }

    @ExceptionHandler(HttpClientErrorException.NotFound.class)
    public ResponseEntity<Map<String, String>> notFound() {
        return ResponseEntity.status(HttpStatus.NOT_FOUND).body(Map.of("error", "not-found"));
    }

    @ExceptionHandler(HttpClientErrorException.Conflict.class)
    public ResponseEntity<Map<String, String>> soldOut() {
        return ResponseEntity.status(HttpStatus.CONFLICT).body(Map.of("error", "sold-out"));
    }

    @ExceptionHandler(HttpClientErrorException.BadRequest.class)
    public ResponseEntity<Map<String, String>> invalidRequest() {
        return ResponseEntity.badRequest().body(Map.of("error", "invalid-request"));
    }

    @ExceptionHandler(Deadline.ExceededException.class)
    public ResponseEntity<Map<String, String>> deadlineExceeded() {
        return ResponseEntity.status(HttpStatus.GATEWAY_TIMEOUT).body(Map.of("error", "deadline-exceeded"));
    }

    @ExceptionHandler(RestClientException.class)
    public ResponseEntity<Map<String, String>> dependencyFailure() {
        return ResponseEntity.status(HttpStatus.INTERNAL_SERVER_ERROR).body(Map.of("error", "dependency-failure"));
    }

    @ExceptionHandler(ExchangeClient.InvalidRateException.class)
    public ResponseEntity<Map<String, String>> invalidRate() {
        return ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE).body(Map.of("error", "invalid-rate"));
    }

    @ExceptionHandler(DependencyCircuitBreaker.CircuitOpenException.class)
    public ResponseEntity<Map<String, String>> circuitOpen() {
        return ResponseEntity.status(HttpStatus.SERVICE_UNAVAILABLE)
            .header(HttpHeaders.RETRY_AFTER, "2")
            .body(Map.of("error", "dependency-circuit-open"));
    }
}
