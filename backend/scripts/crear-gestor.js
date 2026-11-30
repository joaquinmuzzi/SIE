// Crea la primera cuenta de gestor en una instalacion nueva (no hay registro publico).
// Uso:  node scripts/crear-gestor.js <email> <nombre> <apellido>
// Muestra una contrasena temporal: hay que cambiarla en el primer ingreso.
require('dotenv').config();
const { pool } = require('../config/db');
const { migrar } = require('../config/migrate');
const User = require('../models/User');
const { generarClaveTemporal } = require('../services/claves');

async function main() {
  const [email, nombre, apellido = ''] = process.argv.slice(2);
  if (!email || !nombre || !/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
    console.error('Uso: node scripts/crear-gestor.js <email> <nombre> <apellido>');
    process.exitCode = 1;
    return;
  }
  // Deja la base al dia antes de crear la cuenta (las migraciones son idempotentes)
  await migrar();
  const [existe] = await pool.query('SELECT 1 FROM usuarios WHERE email = ?', [email]);
  if (existe.length) {
    console.error(`Ya existe una cuenta con el email ${email}. Para recuperar el acceso, otro gestor puede restablecer su clave.`);
    process.exitCode = 1;
    return;
  }
  const clave = generarClaveTemporal();
  await User.create({ nombre, apellido, email, password: clave, rol: 'gestor', debe_cambiar_clave: true });
  console.log(`Cuenta de gestor creada para ${email}`);
  console.log(`Contrasena temporal: ${clave}`);
  console.log('Ingresa al sistema con ese email y contrasena: te va a pedir que la cambies.');
}

main()
  .catch((e) => { console.error('No se pudo crear el gestor:', e.message); process.exitCode = 1; })
  .finally(() => pool.end());
