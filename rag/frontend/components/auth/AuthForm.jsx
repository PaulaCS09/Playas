'use client';

import React, { useState } from 'react';

export default function AuthForm() {
  const [isRegistering, setIsRegistering] = useState(false);
  const [formData, setFormData] = useState({
    nombre_completo: '',
    correo: '',
    cedula: '',
    telefono: '',
    password: '',
    role: 'ciudadano',
    department: 'general',
  });
  const [message, setMessage] = useState(null);
  const [sessionInfo, setSessionInfo] = useState(null);

  const handleChange = (e) => {
    setFormData({ ...formData, [e.target.name]: e.target.value });
  };

  const handleSubmit = async (e) => {
    e.preventDefault();
    setMessage(null);

    const endpoint = isRegistering ? '/api/v1/auth/register' : '/api/v1/auth/login';
    const payload = isRegistering
      ? formData
      : { correo: formData.correo, password: formData.password };

    try {
      const response = await fetch(endpoint, {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(payload),
      });

      const data = await response.json();

      if (!response.ok) {
        throw new Error(data.detail || 'Error de autenticación en la API.');
      }

      if (data.access_token) {
        localStorage.setItem('atlas_token', data.access_token);
        setSessionInfo(data);
      }

      setMessage({
        type: 'success',
        text: isRegistering
          ? `Cuenta creada (${data.user_id}). Identidad propagada con rol: ${data.role}.`
          : `Sesión iniciada como ${data.nombre_completo} (${data.correo}).`,
      });
    } catch (err) {
      setMessage({ type: 'error', text: err.message });
    }
  };

  return (
    <div style={{ maxWidth: '420px', margin: '40px auto', padding: '24px', border: '1px solid #d1d5db', borderRadius: '10px', backgroundColor: '#ffffff' }}>
      <h2 style={{ marginBottom: '16px', fontSize: '1.25rem', fontWeight: 'bold' }}>
        {isRegistering ? 'Registro Seguro — ATLAS' : 'Acceso con Identidad Individual'}
      </h2>

      {message && (
        <div
          style={{
            padding: '10px',
            marginBottom: '12px',
            borderRadius: '6px',
            backgroundColor: message.type === 'error' ? '#fee2e2' : '#dcfce7',
            color: message.type === 'error' ? '#991b1b' : '#166534',
            fontSize: '0.9rem',
          }}
        >
          {message.text}
        </div>
      )}

      <form onSubmit={handleSubmit}>
        {isRegistering && (
          <>
            <div style={{ marginBottom: '10px' }}>
              <label style={{ display: 'block', fontSize: '0.85rem' }}>Nombre Completo</label>
              <input type="text" name="nombre_completo" required onChange={handleChange} style={{ width: '100%', padding: '8px', border: '1px solid #ccc', borderRadius: '4px' }} />
            </div>
            <div style={{ marginBottom: '10px' }}>
              <label style={{ display: 'block', fontSize: '0.85rem' }}>Cédula (7-10 dígitos)</label>
              <input type="text" name="cedula" required onChange={handleChange} style={{ width: '100%', padding: '8px', border: '1px solid #ccc', borderRadius: '4px' }} />
            </div>
            <div style={{ marginBottom: '10px' }}>
              <label style={{ display: 'block', fontSize: '0.85rem' }}>Teléfono</label>
              <input type="tel" name="telefono" required onChange={handleChange} style={{ width: '100%', padding: '8px', border: '1px solid #ccc', borderRadius: '4px' }} />
            </div>
            <div style={{ marginBottom: '10px' }}>
              <label style={{ display: 'block', fontSize: '0.85rem' }}>Nivel de Acceso (RBAC)</label>
              <select name="role" value={formData.role} onChange={handleChange} style={{ width: '100%', padding: '8px', border: '1px solid #ccc', borderRadius: '4px' }}>
                <option value="ciudadano">Ciudadano (MIP-PUBLIC)</option>
                <option value="investigador">Investigador (MIP-INTERNAL)</option>
                <option value="gestor_ambiental">Gestor Ambiental (MIP-CONFIDENTIAL)</option>
              </select>
            </div>
          </>
        )}

        <div style={{ marginBottom: '10px' }}>
          <label style={{ display: 'block', fontSize: '0.85rem' }}>Correo Electrónico</label>
          <input type="email" name="correo" required onChange={handleChange} style={{ width: '100%', padding: '8px', border: '1px solid #ccc', borderRadius: '4px' }} />
        </div>

        <div style={{ marginBottom: '14px' }}>
          <label style={{ display: 'block', fontSize: '0.85rem' }}>Contraseña (mínimo 8 caracteres)</label>
          <input type="password" name="password" required onChange={handleChange} style={{ width: '100%', padding: '8px', border: '1px solid #ccc', borderRadius: '4px' }} />
        </div>

        <button type="submit" style={{ width: '100%', padding: '10px', backgroundColor: '#0070f3', color: '#fff', border: 'none', borderRadius: '6px', cursor: 'pointer', fontWeight: '600' }}>
          {isRegistering ? 'Registrar e Iniciar Sesión' : 'Ingresar'}
        </button>
      </form>

      {sessionInfo && (
        <div style={{ marginTop: '14px', padding: '10px', backgroundColor: '#f3f4f6', borderRadius: '6px', fontSize: '0.8rem' }}>
          <strong>Respuesta enmascarada por API:</strong>
          <pre style={{ overflowX: 'auto', marginTop: '4px' }}>
            {JSON.stringify({ user_id: sessionInfo.user_id, nombre: sessionInfo.nombre_completo, correo: sessionInfo.correo, role: sessionInfo.role }, null, 2)}
          </pre>
        </div>
      )}

      <p style={{ marginTop: '15px', textAlign: 'center', fontSize: '0.9rem' }}>
        {isRegistering ? '¿Ya tienes cuenta?' : '¿No tienes cuenta?'}
        <button
          type="button"
          onClick={() => setIsRegistering(!isRegistering)}
          style={{ background: 'none', border: 'none', color: '#0070f3', cursor: 'pointer', textDecoration: 'underline', marginLeft: '5px' }}
        >
          {isRegistering ? 'Inicia sesión' : 'Regístrate aquí'}
        </button>
      </p>
    </div>
  );
}
