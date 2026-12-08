# Image Traceon du Webmail : Roundcube officiel + notre plugin + notre configuration.
# C'est CETTE image qui est déployée en test (docker compose) et analysée par Trivy dans la CI.
#
# Construction : make up (docker compose build), ou : docker build -t traceon-webmail:local app/
FROM roundcube/roundcubemail:1.6.22-apache

# Réglages PHP Traceon (masquage de la version de PHP)
COPY config/php-traceon.ini /usr/local/etc/php/conf.d/zz-traceon.ini

# Configuration Traceon (SMTP authentifié, langue, durée de session), incluse automatiquement par l'image
COPY config/traceon.inc.php /var/roundcube/config/traceon.inc.php

# Plugin « Notes de contact ». Au démarrage, l'image copie /usr/src/roundcubemail dans /var/www/html :
# le plugin est donc placé dans la source, à côté des plugins officiels.
COPY --chown=www-data:www-data plugins/traceon_demo /usr/src/roundcubemail/plugins/traceon_demo
