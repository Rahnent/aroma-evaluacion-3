// --- CONFIGURACIÓN DE GATEWAYS ---
const API_GATEWAY_URL = 'http://localhost:8000/api';
const GRAPHQL_GATEWAY_URL = 'http://localhost:8002/graphql';

function generarCorrelationId() {
    return 'REQ-' + Date.now() + '-' + Math.random().toString(36).substring(2, 7).toUpperCase();
}

// --- NAVEGACIÓN Y MODAL ---
function toggleSidebar() {
    document.getElementById('sidebarMenu').classList.toggle('open');
}

function navigate(viewName) {
    document.querySelectorAll('.spa-view').forEach(v => v.classList.remove('active'));
    const activeView = document.getElementById('view-' + viewName);
    if (activeView) activeView.classList.add('active');
    document.getElementById('sidebarMenu').classList.remove('open');
    window.scrollTo(0, 0);

    if (viewName === 'pedidos') {
        cargarMisPedidos();
    }
}

function showModal(title, text, iconClass = 'fa-circle-info', iconColor = '#4a332a') {
    document.getElementById('modalTitle').innerText = title;
    document.getElementById('modalText').innerText = text;
    const icon = document.getElementById('modalIcon');
    icon.className = `fa-solid ${iconClass} fa-3x mb-15`;
    icon.style.color = iconColor;
    document.getElementById('appModal').classList.add('active');
}

function closeModal() {
    document.getElementById('appModal').classList.remove('active');
}

// --- ESTADO GLOBAL ---
let carritoItems = [];
let procesandoCompra = false;

function actualizarBadgeCarrito() {
    document.getElementById('cart-count').innerText = carritoItems.length;
}

function actualizarEstadoSesionUI() {
    const token = localStorage.getItem('token');
    const clientId = localStorage.getItem('client_id');
    const loginText = document.getElementById('login-text');
    if (token && clientId) {
        loginText.innerText = clientId;
    } else {
        loginText.innerText = 'Login';
    }
}

// --- 1. AUTENTICACIÓN (Auth Service vía API Gateway) ---
function gestionarSesion() {
    const token = localStorage.getItem('token');
    if (token) {
        const cerrar = confirm(`Sesión activa como ${localStorage.getItem('user')} (${localStorage.getItem('client_id')}).\n\n¿Deseas cerrar sesión para cambiar de cuenta?`);
        if (cerrar) {
            localStorage.removeItem('token');
            localStorage.removeItem('client_id');
            localStorage.removeItem('user');
            localStorage.removeItem('rol');
            actualizarEstadoSesionUI();
            showModal('Sesión Cerrada', 'Has cerrado sesión correctamente.', 'fa-right-from-bracket', '#4a332a');
        }
        return;
    }
    iniciarSesion();
}

async function iniciarSesion() {
    const email = prompt("Ingresa tu correo (camila@aroma.cl, diego@aroma.cl o admin@aroma.cl):", "camila@aroma.cl");
    if (!email) return;
    const password = prompt("Ingresa tu contraseña:", "123456");
    if (!password) return;

    const correlationId = generarCorrelationId();

    try {
        const res = await fetch(`${API_GATEWAY_URL}/auth/login`, {
            method: 'POST',
            headers: {
                'Content-Type': 'application/json',
                'X-Correlation-ID': correlationId
            },
            body: JSON.stringify({ email, password })
        });

        const data = await res.json().catch(() => ({}));
        if (!res.ok) throw new Error(data.detail || data.message || `Error ${res.status}`);

        localStorage.setItem('token', data.token);
        localStorage.setItem('client_id', data.client_id);
        localStorage.setItem('user', data.user);
        localStorage.setItem('rol', data.rol);
        actualizarEstadoSesionUI();

        showModal('Sesión Iniciada', `Bienvenido/a ${data.user} (${data.rol}).`, 'fa-user-check', '#5cb85c');
    } catch (error) {
        showModal('Error de Acceso', error.message, 'fa-circle-xmark', '#d9534f');
    }
}

// --- 2. CONSULTA DE CATÁLOGO (Inventory vía API Gateway) ---
document.addEventListener("DOMContentLoaded", () => {
    actualizarEstadoSesionUI();
    cargarProductos();
});

async function cargarProductos() {
    const loadingState = document.getElementById('loading-state');
    const errorState = document.getElementById('error-state');
    const catalogo = document.getElementById('catalogo-productos');

    loadingState.classList.remove('hidden');
    errorState.classList.add('hidden');
    catalogo.classList.add('hidden');
    catalogo.innerHTML = '';
    const correlationId = generarCorrelationId();

    try {
        const response = await fetch(`${API_GATEWAY_URL}/inventory/productos`, {
            method: 'GET',
            headers: {
                'Content-Type': 'application/json',
                'X-Correlation-ID': correlationId
            }
        });

        if (!response.ok) throw new Error(`HTTP ${response.status} al consultar inventario`);
        const data = await response.json();

        loadingState.classList.add('hidden');
        renderizarCatalogo(data);
        catalogo.classList.remove('hidden');
    } catch (error) {
        console.error(`[${correlationId}] Error cargando catálogo:`, error);
        loadingState.classList.add('hidden');
        errorState.classList.remove('hidden');
        document.querySelector('#error-state p').innerText = `No se pudo cargar el catálogo: ${error.message} (ID: ${correlationId})`;

    }
}

function renderizarCatalogo(productos) {
    const catalogo = document.getElementById('catalogo-productos');
    if (!productos || productos.length === 0) {
        catalogo.innerHTML = `<div class="col-xs-12 text-center p-20"><p>No hay productos disponibles.</p></div>`;
        return;
    }

    productos.forEach(p => {
        const colDiv = document.createElement('div');
        colDiv.className = 'col-md-4 col-sm-6 col-xs-12';
        colDiv.innerHTML = `
            <div class="product-card">
                <div class="product-img-container">
                    <img src="${p.imagen || 'https://images.unsplash.com/photo-1497935586351-b67a49e012bf?w=400&h=300&fit=crop'}" alt="${p.nombre}" class="product-img">
                </div>
                <div class="product-info">
                    <h4 class="product-title">${p.nombre}</h4>
                    <p class="product-desc">${p.descripcion || ''}</p>
                    <div class="product-price">$${Number(p.precio).toLocaleString('es-CL')}</div><small style="display:block; margin-bottom:8px; color:#6d4c41;">Stock disponible: <strong>${p.stock !== null && p.stock !== undefined ? p.stock : 'N/D'}</strong></small>
                    <button class="btn-primary-custom" onclick="agregarAlCarrito(${p.id}, '${p.nombre}', ${p.precio})">
                        <i class="fa-solid fa-plus"></i> Agregar
                    </button>
                </div>
            </div>
        `;
        catalogo.appendChild(colDiv);
    });
}

function cerrarSesionLocal() {
    ['token', 'client_id', 'user', 'rol'].forEach(k => localStorage.removeItem(k));
    actualizarEstadoSesionUI();
}

function agregarAlCarrito(id, nombre, precio) {
    carritoItems.push({ uid: generarCorrelationId(), id, nombre, precio, cantidad: 1 });
    actualizarBadgeCarrito();
    showModal('¡Agregado!', `Se añadió "${nombre}" a tu pedido.`, 'fa-circle-check', '#5cb85c');
}

async function procesarCompra() {
    if (procesandoCompra) return;

    if (carritoItems.length === 0) {
        showModal('Carrito Vacío', 'Agrega productos antes de confirmar el pedido.', 'fa-basket-shopping', '#f0ad4e');
        return;
    }
    const token = localStorage.getItem('token');
    if (!token) {
        showModal('Inicia sesión', 'Debes iniciar sesión antes de confirmar el pedido.', 'fa-user-lock', '#f0ad4e');
        return;
    }
    const resumen = carritoItems.map(i => i.nombre).join(', ');
    if (!confirm(`¿Confirmar pedido de ${carritoItems.length} producto(s)?\n${resumen}`)) return;

    const correlationId = generarCorrelationId();
    procesandoCompra = true;
    showModal('Procesando...', 'Enviando orden a través del API Gateway...', 'fa-spinner fa-spin', '#4a332a');

    const resultados = [];   // compras confirmadas por el servidor
    const rechazados = [];   // rechazos definitivos (reglas de negocio): reintentar con la misma clave fallaria igual
    let fallo = null;        // fallo transitorio (pago o servicio caido): el item se conserva y se puede reintentar
    try {
        for (const item of [...carritoItems]) {
            const response = await fetch(`${API_GATEWAY_URL}/comprar`, {
                method: 'POST',
                headers: {
                    'Content-Type': 'application/json',
                    'X-Correlation-ID': correlationId,
                    'X-Idempotency-Key': `IDEM-${item.uid}`,
                    'Authorization': `Bearer ${token}`
                },
                body: JSON.stringify({ producto: item.nombre.toLowerCase(), cantidad: item.cantidad || 1 })
            });
            const data = await response.json().catch(() => ({}));

            if (response.ok) {
                resultados.push({ nombre: item.nombre, id: data.order.id, estado: data.order.estado, duplicado: data.duplicado, reanudado: data.reanudado });
                carritoItems = carritoItems.filter(c => c.uid !== item.uid);
                actualizarBadgeCarrito();
                continue;
            }

            if (response.status === 401) {
                cerrarSesionLocal();
                throw new Error(`${data.detail || 'Sesión inválida o expirada.'} Inicia sesión nuevamente.`);
            }

            const detalle = data.detail || data.message || `Error ${response.status} en el servidor`;
            if ([400, 404, 409].includes(response.status)) {
                // Rechazo definitivo (stock insuficiente, producto inexistente, orden cancelada):
                // el item sale del carrito para no bloquear al resto ni repetir el mismo error.
                rechazados.push({ nombre: item.nombre, detalle });
                carritoItems = carritoItems.filter(c => c.uid !== item.uid);
                actualizarBadgeCarrito();
                continue;
            }

            // 402, 502, 503...: fallo transitorio. Se detiene y se conserva el item (mismo uid = misma clave).
            fallo = detalle;
            break;
        }
    } catch (error) {
        fallo = error.message;
    } finally {
        procesandoCompra = false;
        cargarProductos();
    }

    const lineas = [];
    resultados.forEach(r => lineas.push(
        `OK - ${r.nombre}: orden #${r.id} ${r.estado}` +
        (r.duplicado ? ' (ya procesado antes, sin nuevo cobro)' : r.reanudado ? ' (reanudado tras fallo previo)' : '')));
    rechazados.forEach(r => lineas.push(`Rechazado - ${r.nombre}: ${r.detalle} (se quitó del carrito)`));
    if (fallo) {
        lineas.push(`Error - ${fallo}`);
        if (carritoItems.length) {
            lineas.push(`${carritoItems.length} producto(s) siguen en tu carrito; puedes reintentar sin duplicar cobros.`);
        }
    }
    lineas.push(`Correlation ID: ${correlationId}`);

    const todoOk = !fallo && rechazados.length === 0;
    const titulo = todoOk ? 'Pedido procesado' : (resultados.length ? 'Pedido procesado parcialmente' : 'Error en el Pedido');
    showModal(titulo, lineas.join('\n'),
        todoOk ? 'fa-circle-check' : 'fa-circle-xmark',
        todoOk ? '#5cb85c' : '#d9534f');
}

// --- 4. AGREGACIÓN GRAPHQL (Clients + Orders vía GraphQL Gateway) ---
async function cargarMisPedidos() {
    const loading = document.getElementById('pedidos-loading');
    const errorBox = document.getElementById('pedidos-error');
    const errorText = document.getElementById('pedidos-error-text');
    const perfilBox = document.getElementById('perfil-cliente-box');
    const tablaWrapper = document.getElementById('tabla-pedidos-wrapper');
    const tbody = document.getElementById('pedidos-tbody');

    loading.classList.remove('hidden');
    errorBox.classList.add('hidden');
    perfilBox.classList.add('hidden');
    tablaWrapper.classList.add('hidden');
    tbody.innerHTML = '';

    const token = localStorage.getItem('token');
    const clientId = localStorage.getItem('client_id') || 'cliente_1';
    const correlationId = generarCorrelationId();

    const query = `
        query ObtenerPerfil($clientId: String!) {
            perfilCliente(clientId: $clientId) {
                id
                nombre
                email
                rol
                pedidos {
                    id
                    producto
                    cantidad
                    total
                    estado
                }
            }
        }
    `;

    try {
        const headers = {
            'Content-Type': 'application/json',
            'X-Correlation-ID': correlationId
        };
        if (token) {
            headers['Authorization'] = `Bearer ${token}`;
        }

        const res = await fetch(GRAPHQL_GATEWAY_URL, {
            method: 'POST',
            headers,
            body: JSON.stringify({ query, variables: { clientId } })
        });

        const json = await res.json().catch(() => ({}));

        if (!res.ok || (json.errors && json.errors.length > 0)) {
            const msg = json.errors ? json.errors[0].message : `Error HTTP ${res.status}`;
            throw new Error(msg);
        }

        const perfil = json.data.perfilCliente;
        perfilBox.innerHTML = `
            <strong>Cliente:</strong> ${perfil.nombre} (${perfil.id}) &nbsp;|&nbsp;
            <strong>Correo:</strong> ${perfil.email} &nbsp;|&nbsp;
            <strong>Rol:</strong> <span class="label label-default">${perfil.rol}</span>
        `;
        perfilBox.classList.remove('hidden');

        if (!perfil.pedidos || perfil.pedidos.length === 0) {
            tbody.innerHTML = `<tr><td colspan="5" class="text-center">Aún no tienes pedidos registrados.</td></tr>`;
        } else {
            perfil.pedidos.forEach(p => {
                const tr = document.createElement('tr');
                tr.innerHTML = `
                    <td>#${p.id}</td>
                    <td style="text-transform:capitalize;">${p.producto}</td>
                    <td>${p.cantidad}</td>
                    <td>$${Number(p.total).toLocaleString('es-CL')}</td>
                    <td><span class="label label-success">${p.estado}</span></td>
                `;
                tbody.appendChild(tr);
            });
        }

        loading.classList.add('hidden');
        tablaWrapper.classList.remove('hidden');
      } catch (error) {
        console.error(`[${correlationId}] Error en GraphQL:`, error);
        if (/sesión inválida|no autorizado/i.test(error.message)) cerrarSesionLocal();
        loading.classList.add('hidden');
        errorText.innerText = `${error.message} (Correlation ID: ${correlationId})`;
        errorBox.classList.remove('hidden');
    }
}