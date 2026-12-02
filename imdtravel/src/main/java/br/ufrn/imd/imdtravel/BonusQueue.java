package br.ufrn.imd.imdtravel;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.List;

@Component
public class BonusQueue {

    public record PendingBonus(String id, String user, long bonus) {}

    private final ObjectMapper mapper = new ObjectMapper();
    private final Path file;
    private final Path tmpFile;
    private final int maxSize;
    private final List<PendingBonus> items;
    private int reserved;

    public BonusQueue(
        @Value("${SALES_DATA_DIR:data/sales}") String dataDir,
        @Value("${BONUS_QUEUE_MAX:1000}") int maxSize
    ) throws IOException {
        Path dir = Path.of(dataDir);
        Files.createDirectories(dir);
        this.file = dir.resolve("bonus-queue.json");
        this.tmpFile = dir.resolve("bonus-queue.json.tmp");
        this.maxSize = maxSize;
        this.items = load();
    }

    public synchronized boolean reserve() {
        if (items.size() + reserved >= maxSize) {
            return false;
        }

        reserved++;
        return true;
    }

    public synchronized void release() {
        if (reserved > 0) {
            reserved--;
        }
    }

    public synchronized void add(PendingBonus bonus) throws IOException {
        items.add(bonus);
        save();
    }

    public synchronized List<PendingBonus> pending() {
        return List.copyOf(items);
    }

    public synchronized void remove(String id) throws IOException {
        if (items.removeIf(item -> item.id().equals(id))) {
            save();
        }
    }

    public synchronized int size() {
        return items.size();
    }

    private List<PendingBonus> load() throws IOException {
        if (Files.notExists(file)) {
            return new ArrayList<>();
        }

        return new ArrayList<>(mapper.readValue(file.toFile(), new TypeReference<List<PendingBonus>>() {}));
    }

    private void save() throws IOException {
        mapper.writeValue(tmpFile.toFile(), items);
        Files.move(tmpFile, file, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
    }
}
