require('dotenv').config();
const express = require('express');
const cors = require('cors');
const { connectDB } = require('./config/db');
const { migrar } = require('./config/migrate');
const { iniciarCiclo } = require('./services/ciclo');
const cicloRepository = require('./repositories/cicloRepository');
const mailer = require('./services/mailer');

// Conecta, aplica las migraciones pendientes y recien despues arranca el control de plazos de los informes
connectDB()
  .then(migrar)
  .then(() => iniciarCiclo({ repositorio: cicloRepository, mailer }))
  .catch((error) => console.error('Error al iniciar (migraciones/ciclo):', error.message));

const app = express();

// Origenes permitidos separados por coma (ej. CORS_ORIGIN=http://localhost:5173 en desarrollo)
const allowedOrigins = (process.env.CORS_ORIGIN || 'https://sistemadegestiondeinformes.netlify.app')
  .split(',')
  .map((o) => o.trim());

app.use(cors({
  origin: allowedOrigins,
  methods: ['GET', 'POST', 'PUT', 'PATCH', 'DELETE'],
  credentials: true,
}));
app.use(express.json());

app.use('/api/auth', require('./routes/authRoutes'));
app.use('/api/reports', require('./routes/reportRoutes'));
app.use('/api/cursos', require('./routes/cursoRoutes'));

// Instalacion local (un solo servidor): el backend tambien sirve la pagina ya compilada.
// FRONTEND_DIST es la carpeta frontend/dist; en Railway no se define y la pagina va por Netlify.
if (process.env.FRONTEND_DIST) {
  const path = require('path');
  const dist = path.resolve(process.env.FRONTEND_DIST);
  app.use(express.static(dist));
  // La pagina maneja sus propias rutas (/login, /usuarios, ...): todo lo que no es /api devuelve index.html
  app.get(/^\/(?!api\/).*/, (req, res) => res.sendFile(path.join(dist, 'index.html')));
}

app.get('/', (req, res) => {
  res.send('API del Sistema de Informes Escolares corriendo...');
});

const PORT = process.env.PORT || 5000;

app.listen(PORT, () => {
  console.log(`Server running in ${process.env.NODE_ENV} mode on port ${PORT}`);
});
