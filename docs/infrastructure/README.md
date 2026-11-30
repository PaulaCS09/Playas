# Infraestructura de PLAYAS

Documentación de la plataforma AWS (AWS Academy Learner Lab). Lo que hacen
los scripts lo definen los propios scripts y sus tests; estos documentos
explican cómo se combinan.

| Documento | Contenido |
|---|---|
| [ARCHITECTURE.md](ARCHITECTURE.md) | Diagrama, stacks, dependencias, contratos entre stacks y Terraform State |
| [adr/](adr/README.md) | Decisiones de arquitectura: contexto, alternativas y consecuencias |
| [CONTROLS.md](CONTROLS.md) | Matriz control → implementación → prueba que lo verifica |
| [DEPLOYMENT.md](DEPLOYMENT.md) | Uso de `scripts/playas.sh`: primer despliegue, actualización, respaldo cifrado |
| [AWS_ACADEMY.md](AWS_ACADEMY.md) | Permisos, límites de Learner Lab y costes |
| [evidencias/](evidencias/README.md) | Mediciones reales enmascaradas de despliegues |
| [TROUBLESHOOTING.md](TROUBLESHOOTING.md) | Errores frecuentes y cómo resolverlos |

La instalación paso a paso de la variante económica está en el
[README raíz](../../README.md#instalación-paso-a-paso-variante-económica), junto con las operaciones del
State (migración manual, rollback y recuperación de versiones). La guía de la
variante escalable y el bastion están en [DEPLOYMENT.md](DEPLOYMENT.md#variante-escalable).
Los diagramas están en [img/](img/arquitectura-economica.png).
