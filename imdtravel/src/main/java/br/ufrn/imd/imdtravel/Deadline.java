package br.ufrn.imd.imdtravel;

import java.time.Duration;

public record Deadline(long endNanos) {

    public static class ExceededException extends RuntimeException {}

    public static Deadline after(Duration budget) {
        return new Deadline(System.nanoTime() + budget.toNanos());
    }

    public Duration remaining() {
        return Duration.ofNanos(endNanos - System.nanoTime());
    }

    public Duration timeoutFor(Duration nominal) {
        Duration remaining = remaining();

        if (remaining.isNegative() || remaining.isZero()) {
            throw new ExceededException();
        }

        return remaining.compareTo(nominal) < 0 ? remaining : nominal;
    }

    public Duration fullTimeoutFor(Duration nominal) {
        if (remaining().compareTo(nominal) < 0) {
            throw new ExceededException();
        }

        return nominal;
    }
}
