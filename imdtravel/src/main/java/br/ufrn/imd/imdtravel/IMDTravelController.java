package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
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

@RestController
public class IMDTravelController {

    public record BuyTicketRequest(String flight, String day, String user) {}
    public record BuyTicketResponse(String transactionId, String flight, String day, String user, BigDecimal valueUSD, BigDecimal valueBRL, BigDecimal rate, String rateAsOf, long bonus, boolean degraded, List<String> degradations) {}
    private final Instant startedAt = Instant.now();
    private final AirlinesHubClient airlinesHub;
    private final ExchangeClient exchange;
    private final FidelityClient fidelity;
    private final SalesLog salesLog;
    private final Duration buyDeadline;

    public IMDTravelController(
        AirlinesHubClient airlinesHub,
        ExchangeClient exchange,
        FidelityClient fidelity,
        SalesLog salesLog,
        @Value("${BUY_DEADLINE_MS:4500}") long buyDeadlineMs
    ) {
        this.airlinesHub = airlinesHub;
        this.exchange = exchange;
        this.fidelity = fidelity;
        this.salesLog = salesLog;
        this.buyDeadline = Duration.ofMillis(buyDeadlineMs);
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

    @PostMapping("/buyTicket")
    public ResponseEntity<?> buyTicket(
        @RequestBody BuyTicketRequest request,
        @RequestAttribute(RequestLoggingFilter.CORRELATION_HEADER) String correlationId
    ) throws IOException {
        long start = System.nanoTime();
        Deadline deadline = Deadline.after(buyDeadline);

        if (request.flight() == null || request.day() == null || request.day().isBlank()
            || request.user() == null || request.user().isBlank()) {
            return ResponseEntity.badRequest().body(Map.of("error", "invalid-request"));
        }

        List<String> degradations = new ArrayList<>();

        AirlinesHubClient.FlightResponse flight = airlinesHub.flight(request.flight(), request.day(), correlationId, deadline);
        ExchangeClient.ConvertResponse conversion = exchange.convert(correlationId, deadline);

        AirlinesHubClient.SellResponse sale;
        try {
            sale = airlinesHub.sell(request.flight(), request.day(), correlationId, deadline);
        } catch (AirlinesHubClient.SaleUnknownException e) {
            return ResponseEntity.status(HttpStatus.ACCEPTED).body(Map.of("status", "sale-unknown"));
        }

        long bonus = flight.priceUSD().longValue();

        fidelity.bonus(request.user(), bonus, correlationId, deadline);

        BigDecimal valueBRL = flight.priceUSD().multiply(conversion.rate()).setScale(2, RoundingMode.HALF_UP);

        salesLog.append(new SalesLog.Sale(correlationId, sale.transactionId(), request.flight(), request.day(),
            request.user(), flight.priceUSD(), valueBRL, Instant.now().toString()));

        Map<String, Object> saleInfo = new LinkedHashMap<>();
        saleInfo.put("transactionId", sale.transactionId());
        saleInfo.put("flight", request.flight());
        saleInfo.put("day", request.day());
        saleInfo.put("user", request.user());
        saleInfo.put("valueBRL", valueBRL);
        JsonLogger.log(correlationId, "venda.registrada", (System.nanoTime() - start) / 1_000_000, saleInfo);

        return ResponseEntity.status(HttpStatus.CREATED).body(new BuyTicketResponse(sale.transactionId(),
            request.flight(), request.day(), request.user(), flight.priceUSD(), valueBRL, conversion.rate(),
            conversion.asOf(), bonus, !degradations.isEmpty(), degradations));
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
}
