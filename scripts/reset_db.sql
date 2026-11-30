-- Restaura el estado inicial de datos de prueba (ficticios)
TRUNCATE TABLE payments, orders, inventory_movements RESTART IDENTITY CASCADE;

INSERT INTO clients (id, nombre, email, rol) VALUES
('cliente_1', 'Camila Rojas', 'camila@aroma.cl', 'cliente'),
('cliente_2', 'Diego Munoz', 'diego@aroma.cl', 'cliente'),
('admin_1', 'Admin Aroma', 'admin@aroma.cl', 'admin')
ON CONFLICT (id) DO NOTHING;

INSERT INTO inventory (producto, stock) VALUES
('latte', 15),
('espresso', 20),
('capuchino', 5)
ON CONFLICT (producto) DO UPDATE SET stock = EXCLUDED.stock;
