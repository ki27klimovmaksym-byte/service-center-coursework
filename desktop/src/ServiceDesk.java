import com.google.gson.JsonArray;
import com.google.gson.JsonElement;
import com.google.gson.JsonObject;

import javax.swing.*;
import javax.swing.border.EmptyBorder;
import javax.swing.table.DefaultTableModel;
import java.awt.*;
import java.time.OffsetDateTime;
import java.time.ZoneId;
import java.time.format.DateTimeFormatter;
import java.util.Arrays;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutionException;
import java.util.function.Consumer;

public final class ServiceDesk {
    enum Status {
        ALL("Усі статуси"), RECEIVED("Прийнято"), DIAGNOSIS("Діагностика"),
        WAITING_PARTS("Очікує запчастин"), IN_REPAIR("У ремонті"), READY("Готово до видачі"),
        ISSUED("Видано"), CANCELLED("Скасовано");
        final String label;
        Status(String label) { this.label = label; }
        public String toString() { return label; }
    }

    private final JFrame window = new JFrame("Сервіс Майстер");
    private final JTextField serial = new JTextField(16);
    private final JComboBox<Status> status = new JComboBox<>(Status.values());
    private final JTable orders = table("№", "Пристрій", "Серійний номер", "Клієнт", "Статус", "Прийнято");
    private final JTable stock = table("Артикул", "Запчастина", "На складі", "У резерві", "Доступно");
    private final JLabel count = new JLabel(" ");
    private JsonArray rows = new JsonArray();
    private ServiceApi api;
    private String role;

    static String field(JsonObject row, String name) {
        JsonElement value = row.get(name);
        return value == null || value.isJsonNull() ? "—" : value.getAsString();
    }

    static String date(String value) {
        if (value.equals("—")) return value;
        return OffsetDateTime.parse(value).atZoneSameInstant(ZoneId.systemDefault())
                .format(DateTimeFormatter.ofPattern("dd.MM.yyyy HH:mm"));
    }

    static JTable table(String... columns) {
        JTable result = new JTable(new DefaultTableModel(columns, 0) {
            public boolean isCellEditable(int row, int column) { return false; }
        });
        result.setRowHeight(32);
        result.setFillsViewportHeight(true);
        result.setSelectionMode(ListSelectionModel.SINGLE_SELECTION);
        result.setShowVerticalLines(false);
        result.getTableHeader().setReorderingAllowed(false);
        return result;
    }

    private static JButton button(String name, Runnable action) {
        JButton button = new JButton(name);
        button.addActionListener(event -> action.run());
        return button;
    }

    private static JPanel padded(LayoutManager layout) {
        JPanel panel = new JPanel(layout);
        panel.setBorder(new EmptyBorder(14, 18, 14, 18));
        return panel;
    }

    private static JPanel form(String[] labels, JComponent... inputs) {
        JPanel form = new JPanel(new GridBagLayout());
        GridBagConstraints c = new GridBagConstraints();
        c.gridx = 0;
        c.weightx = 1;
        c.fill = GridBagConstraints.HORIZONTAL;
        c.anchor = GridBagConstraints.WEST;
        for (int i = 0; i < inputs.length; i++) {
            c.gridy = 2 * i;
            c.insets = new Insets(8, 0, 3, 0);
            JLabel label = new JLabel(labels[i]);
            label.setLabelFor(inputs[i]);
            form.add(label, c);
            c.gridy++;
            c.insets = new Insets(0, 0, 4, 0);
            form.add(inputs[i], c);
        }
        return form;
    }

    // A modal progress window prevents overlapping writes while Swing continues processing paint events.
    private <T> void load(Window owner, String title, Callable<T> work, Consumer<T> done) {
        JDialog wait = new JDialog(owner, title, Dialog.ModalityType.APPLICATION_MODAL);
        wait.setDefaultCloseOperation(WindowConstants.DO_NOTHING_ON_CLOSE);
        JProgressBar bar = new JProgressBar();
        bar.setIndeterminate(true);
        JPanel box = padded(new BorderLayout(8, 8));
        box.add(new JLabel(title), BorderLayout.NORTH);
        box.add(bar);
        wait.setContentPane(box);
        wait.pack();
        wait.setLocationRelativeTo(owner);
        SwingWorker<T, Void> worker = new SwingWorker<>() {
            protected T doInBackground() throws Exception { return work.call(); }
            protected void done() {
                wait.dispose();
                T result;
                try {
                    result = get();
                } catch (ExecutionException error) {
                    JOptionPane.showMessageDialog(owner, error.getCause().getMessage(), "Не вдалося виконати дію", JOptionPane.ERROR_MESSAGE);
                    return;
                } catch (InterruptedException error) {
                    Thread.currentThread().interrupt();
                    return;
                }
                done.accept(result);
            }
        };
        worker.execute();
        wait.setVisible(true);
    }

    private void login() {
        api = null;
        role = null;
        rows = new JsonArray();
        for (JTable grid : new JTable[]{orders, stock}) ((DefaultTableModel) grid.getModel()).setRowCount(0);
        serial.setText("");
        status.setSelectedItem(Status.ALL);
        count.setText(" ");
        JTextField name = new JTextField("reception", 22);
        JPasswordField password = new JPasswordField(22);
        JPanel box = padded(new GridBagLayout());
        JPanel fields = form(new String[]{"Логін працівника", "Пароль"}, name, password);
        JPanel card = padded(new BorderLayout(0, 16));
        JLabel title = new JLabel("Сервіс Майстер");
        title.setFont(title.getFont().deriveFont(Font.BOLD, 30f));
        card.add(title, BorderLayout.NORTH);
        card.add(fields);
        JButton enter = button("Увійти", () -> {
            char[] secret = password.getPassword();
            ServiceApi candidate = new ServiceApi(name.getText().trim(), secret);
            Arrays.fill(secret, '\0');
            password.setText("");
            load(window, "Вхід до сервісного центру", candidate::role, verified -> {
                api = candidate;
                role = verified;
                workspace(name.getText().trim());
            });
        });
        card.add(enter, BorderLayout.SOUTH);
        box.add(card);
        window.setContentPane(box);
        window.getRootPane().setDefaultButton(enter);
        window.revalidate();
        window.repaint();
        password.requestFocusInWindow();
    }

    private void workspace(String login) {
        JPanel page = new JPanel(new BorderLayout());
        JPanel header = padded(new BorderLayout());
        header.setBackground(new Color(28, 63, 66));
        JLabel brand = new JLabel("Сервіс Майстер");
        brand.setFont(brand.getFont().deriveFont(Font.BOLD, 24f));
        brand.setForeground(Color.WHITE);
        header.add(brand, BorderLayout.WEST);
        header.add(button("Вийти · " + login, this::login), BorderLayout.EAST);
        page.add(header, BorderLayout.NORTH);

        JTabbedPane tabs = new JTabbedPane();
        JPanel repairs = padded(new BorderLayout(0, 10));
        JPanel toolbar = new JPanel(new FlowLayout(FlowLayout.LEADING, 6, 2));
        toolbar.add(new JLabel("Серійний номер"));
        toolbar.add(serial);
        toolbar.add(status);
        JButton search = button("Знайти", this::reloadOrders);
        toolbar.add(search);
        if ("app_receptionist".equals(role)) toolbar.add(button("＋ Прийняти ноутбук", this::intake));
        repairs.add(toolbar, BorderLayout.NORTH);
        repairs.add(new JScrollPane(orders));
        JPanel foot = new JPanel(new BorderLayout());
        foot.add(count, BorderLayout.WEST);
        foot.add(button("Відкрити картку", this::openSelected), BorderLayout.EAST);
        repairs.add(foot, BorderLayout.SOUTH);
        tabs.addTab("Замовлення", repairs);

        JPanel warehouse = padded(new BorderLayout(0, 8));
        warehouse.add(new JScrollPane(stock));
        warehouse.add(button("Оновити залишки", this::reloadStock), BorderLayout.SOUTH);
        tabs.addTab("Склад запчастин", warehouse);
        tabs.addChangeListener(event -> {
            window.getRootPane().setDefaultButton(tabs.getSelectedIndex() == 0 ? search : null);
            if (tabs.getSelectedIndex() == 1) reloadStock();
        });
        page.add(tabs);
        window.setContentPane(page);
        window.getRootPane().setDefaultButton(search);
        window.revalidate();
        window.repaint();
        reloadOrders();
    }

    private void reloadOrders() {
        String filter = serial.getText();
        Status selected = (Status) status.getSelectedItem();
        load(window, "Завантаження замовлень", () -> api.orders(filter, selected == Status.ALL ? "" : selected.name()), result -> {
            rows = result;
            DefaultTableModel model = (DefaultTableModel) orders.getModel();
            model.setRowCount(0);
            for (JsonElement element : rows) {
                JsonObject row = element.getAsJsonObject();
                model.addRow(new Object[]{field(row,"id"), field(row,"model_name"), field(row,"serial_number"),
                        field(row,"client_name"), Status.valueOf(field(row,"status")), date(field(row,"opened_at"))});
            }
            if (model.getRowCount() > 0) orders.setRowSelectionInterval(0, 0);
            count.setText("Знайдено замовлень: " + rows.size());
        });
    }

    private void reloadStock() {
        load(window, "Завантаження залишків", api::catalogs, catalogs -> {
            DefaultTableModel model = (DefaultTableModel) stock.getModel();
            model.setRowCount(0);
            for (JsonElement element : catalogs.getAsJsonArray("parts")) {
                JsonObject part = element.getAsJsonObject();
                model.addRow(new Object[]{field(part,"sku"), field(part,"part_name"), field(part,"physical_qty"),
                        field(part,"reserved_qty"), field(part,"available_qty")});
            }
        });
    }

    private void openSelected() {
        int selected = orders.getSelectedRow();
        if (selected >= 0) openCard(rows.get(selected).getAsJsonObject().get("id").getAsLong());
    }

    private void openCard(long id) {
        load(window, "Завантаження картки", () -> api.order(id), card -> {
            JDialog dialog = new JDialog(window, "Замовлення №" + id, true);
            JPanel panel = padded(new BorderLayout(0, 12));
            Status current = Status.valueOf(field(card, "status"));
            JLabel heading = new JLabel("№ " + id + "    " + field(card, "model_name") + "    ·    " + current);
            heading.setFont(heading.getFont().deriveFont(Font.BOLD, 20f));
            panel.add(heading, BorderLayout.NORTH);
            JTextArea content = new JTextArea(describe(card));
            content.setEditable(false);
            content.setLineWrap(true);
            content.setWrapStyleWord(true);
            content.setMargin(new Insets(10, 12, 10, 12));
            content.setCaretPosition(0);
            panel.add(new JScrollPane(content));
            JPanel actions = new JPanel(new FlowLayout(FlowLayout.TRAILING));
            actions.add(button("Оновити", () -> { dialog.dispose(); openCard(id); }));
            if (("app_receptionist".equals(role) || "app_master".equals(role))
                    && current != Status.ISSUED && current != Status.CANCELLED) {
                JComboBox<Status> next = new JComboBox<>(transitions(current));
                actions.add(next);
                actions.add(button("Змінити статус", () -> {
                    Status target = (Status) next.getSelectedItem();
                    if ((target == Status.CANCELLED || target == Status.ISSUED) &&
                            JOptionPane.showConfirmDialog(dialog, "Закрити замовлення зі статусом «" + target + "»?",
                                    "Закриття ремонту", JOptionPane.YES_NO_OPTION) != JOptionPane.YES_OPTION) return;
                    load(dialog, "Збереження статусу", () -> {
                        api.change(id, card.get("row_version").getAsInt(), target.name());
                        return id;
                    }, changed -> { dialog.dispose(); reloadOrders(); openCard(changed); });
                }));
            }
            panel.add(actions, BorderLayout.SOUTH);
            dialog.setContentPane(panel);
            dialog.setSize(680, 530);
            dialog.setLocationRelativeTo(window);
            dialog.setDefaultCloseOperation(WindowConstants.DISPOSE_ON_CLOSE);
            dialog.setVisible(true);
        });
    }

    static Status[] transitions(Status current) {
        switch (current) {
            case RECEIVED: return new Status[]{Status.DIAGNOSIS, Status.WAITING_PARTS, Status.IN_REPAIR, Status.CANCELLED};
            case DIAGNOSIS: return new Status[]{Status.WAITING_PARTS, Status.IN_REPAIR, Status.READY, Status.CANCELLED};
            case WAITING_PARTS: return new Status[]{Status.IN_REPAIR, Status.DIAGNOSIS, Status.CANCELLED};
            case IN_REPAIR: return new Status[]{Status.READY, Status.DIAGNOSIS, Status.WAITING_PARTS, Status.CANCELLED};
            case READY: return new Status[]{Status.ISSUED, Status.IN_REPAIR, Status.CANCELLED};
            default: return new Status[]{};
        }
    }

    static String describe(JsonObject card) {
        StringBuilder text = new StringBuilder();
        text.append("Клієнт: ").append(field(card,"client_name")).append("   ·   ").append(field(card,"client_phone"))
            .append("\nСерійний номер: ").append(field(card,"serial_number"))
            .append("\nМайстер: ").append(field(card,"master_name"))
            .append("\n\nСкарга клієнта\n").append(field(card,"complaint"))
            .append("\n\nІсторія статусів\n");
        for (JsonElement element : card.getAsJsonArray("status_history")) {
            JsonObject row = element.getAsJsonObject();
            text.append(date(field(row,"changed_at"))).append("    ").append(Status.valueOf(field(row,"new_status"))).append('\n');
        }
        text.append("\nКошториси\n");
        JsonArray estimates = card.getAsJsonArray("estimates");
        if (estimates.size() == 0) text.append("Кошторис ще не складено.\n");
        for (JsonElement element : estimates) {
            JsonObject row = element.getAsJsonObject();
            text.append("Версія ").append(field(row,"version_number")).append("    ").append(field(row,"total_amount"))
                .append(" грн").append(row.get("is_approved").getAsBoolean() ? "    ·    погоджено" : "").append('\n');
        }
        return text.toString();
    }

    private static final class Choice {
        final long id;
        final String label;
        Choice(JsonObject row, String name, String extra) {
            id = row.get("id").getAsLong();
            label = field(row, name) + "   ·   " + field(row, extra);
        }
        public String toString() { return label; }
    }

    private static JComboBox<Choice> choices(JsonArray rows, String name, String extra) {
        JComboBox<Choice> box = new JComboBox<>();
        for (JsonElement row : rows) box.addItem(new Choice(row.getAsJsonObject(), name, extra));
        return box;
    }

    private void intake() {
        load(window, "Завантаження довідників", api::catalogs, catalogs -> {
            JComboBox<Choice> devices = choices(catalogs.getAsJsonArray("devices"), "serial_number", "model_name");
            JComboBox<Choice> clients = choices(catalogs.getAsJsonArray("clients"), "full_name", "phone");
            JTextArea complaint = new JTextArea(4, 32);
            complaint.setLineWrap(true);
            complaint.setWrapStyleWord(true);
            JDialog dialog = new JDialog(window, "Приймання ноутбука", true);
            JPanel panel = padded(new BorderLayout(0, 12));
            panel.add(form(new String[]{"Пристрій", "Клієнт", "Скарга клієнта"}, devices, clients, new JScrollPane(complaint)));
            panel.add(button("Створити замовлення", () -> {
                Choice device = (Choice) devices.getSelectedItem();
                Choice client = (Choice) clients.getSelectedItem();
                String note = complaint.getText().trim();
                if (device == null || client == null || note.isBlank()) {
                    JOptionPane.showMessageDialog(dialog, "Виберіть пристрій і клієнта та заповніть скаргу.");
                    return;
                }
                load(dialog, "Приймання замовлення", () -> api.create(device.id, client.id, note), id -> {
                    dialog.dispose();
                    serial.setText("");
                    status.setSelectedItem(Status.ALL);
                    reloadOrders();
                    openCard(id);
                });
            }), BorderLayout.SOUTH);
            dialog.setContentPane(panel);
            dialog.pack();
            dialog.setLocationRelativeTo(window);
            dialog.setDefaultCloseOperation(WindowConstants.DISPOSE_ON_CLOSE);
            dialog.setVisible(true);
        });
    }

    private void show() {
        orders.addMouseListener(new java.awt.event.MouseAdapter() {
            public void mouseClicked(java.awt.event.MouseEvent e) {
                if (e.getClickCount() == 2 && orders.rowAtPoint(e.getPoint()) >= 0) openSelected();
            }
        });
        window.setDefaultCloseOperation(WindowConstants.EXIT_ON_CLOSE);
        window.setSize(960, 600);
        window.setLocationRelativeTo(null);
        login();
        window.setVisible(true);
    }

    public static void main(String[] args) {
        SwingUtilities.invokeLater(() -> new ServiceDesk().show());
    }
}
