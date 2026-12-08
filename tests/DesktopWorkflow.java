import javax.swing.*;
import java.awt.*;
import java.io.BufferedReader;
import java.io.InputStreamReader;
import java.util.concurrent.Callable;
import java.util.concurrent.FutureTask;

// Runs against the isolated test-api database, interacting with the real Swing forms on the EDT.
public class DesktopWorkflow {
    static <T> T ui(Callable<T> read) throws Exception {
        FutureTask<T> task = new FutureTask<>(read);
        SwingUtilities.invokeAndWait(task);
        return task.get();
    }

    static <T extends Component> T find(Container root, Class<T> type, String text) {
        for (Component component : root.getComponents()) {
            if (!component.isShowing()) continue;
            if (type.isInstance(component) && (text == null ||
                    component instanceof JButton && ((JButton) component).getText().contains(text)))
                return type.cast(component);
            if (component instanceof Container) {
                T match = find((Container) component, type, text);
                if (match != null) return match;
            }
        }
        return null;
    }

    static <T extends Component> T waitFor(String windowTitle, Class<T> type, String text) throws Exception {
        long end = System.nanoTime() + 15_000_000_000L;
        while (System.nanoTime() < end) {
            T value = ui(() -> {
                for (Window window : Window.getWindows()) {
                    String title = window instanceof JFrame ? ((JFrame)window).getTitle() :
                            window instanceof JDialog ? ((JDialog)window).getTitle() : "";
                    if (window.isShowing() && title.startsWith(windowTitle)) {
                        T found = find(window, type, text);
                        if (found != null) return found;
                    }
                }
                return null;
            });
            if (value != null) return value;
            Thread.sleep(60);
        }
        throw new AssertionError("Не знайдено " + type.getSimpleName() + " / " + windowTitle + " / " + text);
    }

    static void click(String title, String button) throws Exception {
        JButton target = waitFor(title, JButton.class, button);
        SwingUtilities.invokeLater(target::doClick);
    }

    public static void main(String[] args) throws Exception {
        try {
            BufferedReader in = new BufferedReader(new InputStreamReader(System.in));
            String login = in.readLine(), password = in.readLine();
            ServiceDesk.main(args);
            String frame = "Сервіс Майстер";
            JTextField name = waitFor(frame, JTextField.class, null);
            JPasswordField pass = waitFor(frame, JPasswordField.class, null);
            ui(() -> { name.setText(login); pass.setText(password); return null; });
            click(frame, "Увійти");
            click(frame, "Прийняти ноутбук");
            JTextArea complaint = waitFor("Приймання ноутбука", JTextArea.class, null);
            ui(() -> { complaint.setText("Перевірка настільного застосунку"); return null; });
            click("Приймання ноутбука", "Створити замовлення");
            String card = "Замовлення №";
            JTextArea before = waitFor(card, JTextArea.class, null);
            if (!ui(before::getText).contains("Перевірка настільного застосунку")) throw new AssertionError("Скарга");
            click(card, "Змінити статус");
            long end = System.nanoTime() + 15_000_000_000L;
            JTextArea after;
            do {
                after = waitFor(card, JTextArea.class, null);
                if (after != before && ui(after::getText).contains("Діагностика")) break;
                if (System.nanoTime() > end) throw new AssertionError("Історія статусів");
                Thread.sleep(60);
            } while (true);
            JTextArea changed = after;
            ui(() -> { SwingUtilities.getWindowAncestor(changed).dispose(); return null; });
            JTextField filter = waitFor(frame, JTextField.class, null);
            ui(() -> { filter.setText("missing-desktop-test"); return null; });
            click(frame, "Знайти");
            JTable repairs = waitFor(frame, JTable.class, null);
            end = System.nanoTime() + 15_000_000_000L;
            while (ui(repairs::getRowCount) != 0) {
                if (System.nanoTime() > end) throw new AssertionError("Фільтр");
                Thread.sleep(60);
            }
            JTabbedPane tabs = waitFor(frame, JTabbedPane.class, null);
            SwingUtilities.invokeLater(() -> tabs.setSelectedIndex(1));
            JTable stock = waitFor(frame, JTable.class, null);
            end = System.nanoTime() + 15_000_000_000L;
            while (ui(stock::getRowCount) == 0) {
                if (System.nanoTime() > end) throw new AssertionError("Залишки");
                Thread.sleep(60);
            }
            System.out.println("Swing → API → PostgreSQL: вхід, приймання, історія, статус, фільтр і склад пройдено.");
        } finally {
            ui(() -> { for (Window w : Window.getWindows()) w.dispose(); return null; });
        }
    }
}
