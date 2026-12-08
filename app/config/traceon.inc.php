<?php
// Configuration Roundcube propre à Traceon.
// Ce fichier est monté dans /var/roundcube/config/ : l'image officielle l'inclut
// automatiquement après sa propre configuration (générée depuis les variables d'environnement).

// --- Envoi des mails : SMTP authentifié ---
// Roundcube s'authentifie auprès du serveur SMTP avec l'identifiant (%u) et le mot de passe (%p)
// de l'utilisatrice connectée. Ce sont les valeurs par défaut de Roundcube 1.6 :
// on les écrit ici pour que ce choix de sécurité soit visible et vérifiable dans le dépôt.
$config['smtp_user'] = '%u';
$config['smtp_pass'] = '%p';

// Journal du dialogue SMTP désactivé en fonctionnement normal (il contiendrait des extraits
// des mails). Il sert seulement, ponctuellement, à prouver que l'envoi est authentifié.
$config['smtp_debug'] = false;

// --- Interface ---
$config['language'] = 'fr_FR';

// --- Session ---
// Durée d'inactivité avant déconnexion, en minutes (défaut Roundcube : 10).
// Portée à 60 pour l'environnement de TEST : le scan DAST réutilise le cookie de session
// d'alice et ne sait pas se reconnecter ; Roundcube renouvelle son cookie d'authentification
// par tranches liées à cette durée. En production, on garderait une valeur courte.
$config['session_lifetime'] = 60;
