package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.atomic.AtomicInteger;

@Component
public class DependencyCircuitBreaker {

    public enum State {
        CLOSED, OPEN, HALF_OPEN
    }

    public static class CircuitOpenException extends RuntimeException {}

    public static class Breaker {
        private final int failureThreshold;
        private final long openDurationMs;
        private final AtomicInteger failures = new AtomicInteger();
        private volatile State state = State.CLOSED;
        private volatile long openedAt;
        private volatile boolean probeInProgress;

        public Breaker(int failureThreshold, long openDurationMs) {
            this.failureThreshold = failureThreshold;
            this.openDurationMs = openDurationMs;
        }

        public synchronized <T> T execute(Callable<T> action) {
            if (state == State.OPEN) {
                if (System.currentTimeMillis() - openedAt < openDurationMs) {
                    throw new CircuitOpenException();
                }

                state = State.HALF_OPEN;
            }

            if (state == State.HALF_OPEN) {
                if (probeInProgress) {
                    throw new CircuitOpenException();
                }

                probeInProgress = true;
            }

            try {
                T result = action.call();
                success();
                return result;
            } catch (RuntimeException e) {
                failure();
                throw e;
            } catch (Exception e) {
                failure();
                throw new RuntimeException(e);
            } finally {
                if (state == State.HALF_OPEN) {
                    probeInProgress = false;
                }
            }
        }

        private synchronized void success() {
            failures.set(0);
            state = State.CLOSED;
            probeInProgress = false;
        }

        private synchronized void failure() {
            if (failures.incrementAndGet() >= failureThreshold || state == State.HALF_OPEN) {
                state = State.OPEN;
                openedAt = System.currentTimeMillis();
            }

            probeInProgress = false;
        }

        public State state() {
            if (state == State.OPEN && System.currentTimeMillis() - openedAt >= openDurationMs) {
                return State.HALF_OPEN;
            }

            return state;
        }
    }

    private final Breaker airlinesHub;
    private final Breaker exchange;
    private final Breaker fidelity;

    public DependencyCircuitBreaker(
        @Value("${BREAKER_FAILURE_THRESHOLD:3}") int failureThreshold,
        @Value("${BREAKER_OPEN_MS:5000}") long openDurationMs
    ) {
        this.airlinesHub = new Breaker(failureThreshold, openDurationMs);
        this.exchange = new Breaker(failureThreshold, openDurationMs);
        this.fidelity = new Breaker(failureThreshold, openDurationMs);
    }

    public Breaker airlinesHub() {
        return airlinesHub;
    }

    public Breaker exchange() {
        return exchange;
    }

    public Breaker fidelity() {
        return fidelity;
    }

    public Map<String, String> states() {
        return Map.of(
            "airlineshub", airlinesHub.state().name(),
            "exchange", exchange.state().name(),
            "fidelity", fidelity.state().name()
        );
    }
}
