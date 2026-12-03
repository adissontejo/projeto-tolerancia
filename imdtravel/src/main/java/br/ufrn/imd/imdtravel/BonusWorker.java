package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.io.IOException;
import java.time.Duration;
import java.util.LinkedHashMap;
import java.util.Map;

@Component
public class BonusWorker {

    private final BonusQueue queue;
    private final FidelityClient fidelity;
    private final Duration bonusTimeout;

    public BonusWorker(
        BonusQueue queue,
        FidelityClient fidelity,
        @Value("${BONUS_TIMEOUT_MS:500}") long bonusTimeoutMs
    ) {
        this.queue = queue;
        this.fidelity = fidelity;
        this.bonusTimeout = Duration.ofMillis(bonusTimeoutMs);
    }

    @Scheduled(fixedDelayString = "${BONUS_RETRY_MS:1000}")
    public void deliverPending() {
        for (BonusQueue.PendingBonus item : queue.pending()) {
            try {
                fidelity.bonus(item.user(), item.bonus(), item.id(), Deadline.after(bonusTimeout));
                queue.remove(item.id());
                log(item, "bonus.creditado");
            } catch (DependencyCircuitBreaker.CircuitOpenException e) {
                return;
            } catch (IOException e) {
                log(item, "bonus.fila.erro");
                return;
            } catch (RuntimeException e) {
                log(item, "bonus.adiado");
                return;
            }
        }
    }

    private void log(BonusQueue.PendingBonus item, String event) {
        Map<String, Object> info = new LinkedHashMap<>();
        info.put("user", item.user());
        info.put("bonus", item.bonus());
        info.put("pending", queue.size());
        JsonLogger.log(item.id(), event, 0, info);
    }
}
