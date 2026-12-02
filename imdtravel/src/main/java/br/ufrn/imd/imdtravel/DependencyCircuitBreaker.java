package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import java.util.Map;
import java.util.concurrent.Callable;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.function.Predicate;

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

        public <T> T execute(Callable<T> action, Predicate<Throwable> isFailure) {
            boolean probe = false;

            synchronized (this) {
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
                    probe = true;
                }
            }

            try {
                T result = action.call();
                success(probe);
                return result;
            } catch (Exception e) {
                if (isFailure.test(e)) {
                    failure(probe);
                } else {
                    releaseProbe(probe);
                }

                if (e instanceof RuntimeException runtimeException) {
                    throw runtimeException;
                }

                throw new RuntimeException(e);
            }
        }

        private synchronized void success(boolean probe) {
            if (probe) {
                state = State.CLOSED;
                failures.set(0);
                probeInProgress = false;
            } else if (state == State.CLOSED) {
                failures.set(0);
            }
        }

        private synchronized void failure(boolean probe) {
            if (probe) {
                state = State.OPEN;
                openedAt = System.currentTimeMillis();
                probeInProgress = false;
                failures.set(failureThreshold);
                return;
            }

            if (state == State.CLOSED && failures.incrementAndGet() >= failureThreshold) {
                state = State.OPEN;
                openedAt = System.currentTimeMillis();
            }
        }

        private synchronized void releaseProbe(boolean probe) {
            if (probe) {
                probeInProgress = false;
            }
        }

        public State state() {
            if (state == State.OPEN && System.currentTimeMillis() - openedAt >= openDurationMs) {
                return State.HALF_OPEN;
            }

            return state;
        }
    }

    private final Breaker airlinesHubFlight;
    private final Breaker airlinesHubSell;
    private final Breaker exchange;
    private final Breaker fidelity;

    public DependencyCircuitBreaker(
        @Value("${BREAKER_FAILURE_THRESHOLD:3}") int failureThreshold,
        @Value("${BREAKER_OPEN_MS:5000}") long openDurationMs
    ) {
        this.airlinesHubFlight = new Breaker(failureThreshold, openDurationMs);
        this.airlinesHubSell = new Breaker(failureThreshold, openDurationMs);
        this.exchange = new Breaker(failureThreshold, openDurationMs);
        this.fidelity = new Breaker(failureThreshold, openDurationMs);
    }

    public Breaker airlinesHubFlight() {
        return airlinesHubFlight;
    }

    public Breaker airlinesHubSell() {
        return airlinesHubSell;
    }

    public Breaker exchange() {
        return exchange;
    }

    public Breaker fidelity() {
        return fidelity;
    }

    public Map<String, String> states() {
        return Map.of(
            "airlineshub-flight", airlinesHubFlight.state().name(),
            "airlineshub-sell", airlinesHubSell.state().name(),
            "exchange", exchange.state().name(),
            "fidelity", fidelity.state().name()
        );
    }
}
