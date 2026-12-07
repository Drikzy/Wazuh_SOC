# Mini SOC Lab — Wazuh (Docker & Hyper-V)

Laboratoire de supervision et de réponse aux incidents basé sur **Wazuh** (SIEM / XDR) déployé sous **Docker**, supervisant une VM **Ubuntu 22.04 LTS** sous **Hyper-V**.

## 1. Architecture

| Composant | Hébergement | Rôle |
| :--- | :--- | :--- |
| **Wazuh (Manager, Indexer, Dashboard)** | Docker (Hôte Windows) | Centralisation des logs, corrélation, visualisation et réponse active. |
| **Endpoint cible (`ubuntu-hyperv`)** | VM Ubuntu 22.04 (Hyper-V) | Machine supervisée exécutant `wazuh-agent` et `openssh-server`. |
| **Attaquant (éphémère)** | Conteneur `kalilinux/kali-rolling` | Simulation de brute-force SSH (`hydra`) et de reconnaissance réseau (`nmap`). |


## 2. Déploiement rapide

- **Stack Wazuh (Docker) :** génération des certificats TLS puis lancement via `docker compose up -d` (Dashboard sur `https://localhost`).
- **Endpoint Ubuntu (Hyper-V) :** installation de `openssh-server` et enrôlement de `wazuh-agent` auprès du Manager Docker.


## 3. Scénario 1 : Détection et blocage d'un Brute-Force SSH

- **Référentiel MITRE ATT&CK :** Credential Access — *Brute Force: Password Guessing* (`T1110.001`).

### Configuration Active Response (`ossec.conf` côté Manager)
Association de `firewall-drop` (`iptables`) à la règle de corrélation brute-force SSH (`5763`) pour bannir l'IP source pendant `180` secondes :

```xml
<ossec_config>
  <command>
    <name>firewall-drop</name>
    <executable>firewall-drop</executable>
    <timeout_allowed>yes</timeout_allowed>
  </command>

  <active-response>
    <disabled>no</disabled>
    <command>firewall-drop</command>
    <location>local</location>
    <rules_id>5763</rules_id>
    <timeout>180</timeout>
  </active-response>
</ossec_config>
```

### Simulation et validation
1. **Préparation :** activation temporaire de `PasswordAuthentication yes` sur `ubuntu-hyperv`.
2. **Attaque :** exécution de `hydra` depuis un conteneur Kali éphémère :
   ```bash
   docker run --rm -v "${PWD}:/work" -w /work kalilinux/kali-rolling bash -c \
     "apt-get update && apt-get install -y hydra && hydra -l badguy -P passwords.txt ssh://172.31.140.28"
   ```
3. **Détection & Remédiation :** remontée de l'alerte `5763` dans **Threat Hunting**, blocage automatique de l'IP pendant `180`s (vérifié dans `/var/ossec/logs/active-responses.log`), puis remise en état de la configuration SSH.

![Alerte SSH Wazuh](Images/Attaque1.png)


## 4. Scénario 2 : Surveillance d'intégrité des fichiers (FIM / Syscheck)

- **Référentiel MITRE ATT&CK (par action simulée) :**
  - **Injection de `backdoor.sh` :** Execution — *Command and Scripting Interpreter: Unix Shell* (`T1059.004`) / Command and Control — *Ingress Tool Transfer* (`T1105`) selon l'angle d'analyse.
  - **Modification de `/opt/app-prod/config.env` :** Impact — *Stored Data Manipulation* (`T1565.001`).
  - **Suppression du fichier injecté (`backdoor.sh`) :** Defense Evasion — *Indicator Removal: File Deletion* (`T1070.004`).

### Configuration Agent (`ossec.conf` sur `ubuntu-hyperv`)
Activation de la surveillance temps réel (`realtime="yes"`) et du suivi des modifications de contenu (`report_changes="yes"`) sur le répertoire critique `/opt/app-prod` :

```xml
<syscheck>
  <disabled>no</disabled>
  <directories realtime="yes" report_changes="yes">/opt/app-prod</directories>
</syscheck>
```

### Simulation et validation
1. **Altération locale (`scripts/run-fim.ps1`) :** injection d'un fichier (`backdoor.sh`), modification de `/opt/app-prod/config.env`, puis suppression du fichier injecté.
2. **Détection SIEM :** remontée immédiate des alertes dans **File Integrity Monitoring** (`554` ajout, `550` modification avec `syscheck.diff`, `553` suppression).

![Alerte FIM Wazuh](Images/Attaque2.png)


## 5. Scénario 3 : Détection de scan de ports (Nmap & UFW)

- **Référentiel MITRE ATT&CK :** Discovery — *Network Service Discovery* (`T1046`).

### Configuration Pare-feu & Règle (`ubuntu-hyperv` & `local_rules.xml`)
Activation de la journalisation `UFW` (`/var/log/ufw.log` supervisé via `<localfile>` dans `ossec.conf`) et ajout d'une règle de corrélation personnalisée dans `/var/ossec/etc/rules/local_rules.xml` sur le manager Wazuh :

```xml
<group name="local,recon,portscan,">
  <rule id="100100" level="10" frequency="10" timeframe="30">
    <if_matched_sid>4100</if_matched_sid>
    <same_source_ip />
    <description>Scan de ports détecté (Nmap) depuis $(srcip) vers $(dstip)</description>
    <mitre>
      <id>T1046</id>
    </mitre>
  </rule>
</group>
```

### Simulation et validation
1. **Reconnaissance réseau (`Nmap` via conteneur Kali) :** exécution d'un scan TCP sur les 100 principaux ports de la cible (`172.19.78.228`), générant les entrées `[UFW BLOCK]` dans `/var/log/ufw.log`.
2. **Détection SIEM :** corrélation de 10 événements pare-feu (`sid: 4100`) en moins de 30 secondes depuis la même IP source (`172.19.64.1`) et déclenchement de l'alerte `100100` (`level: 10`) dans **Security Events**.

![Alerte Scan de ports Wazuh](Images/Attaque3.png)


## 6. Enseignements, réglage des alertes & pistes d'amélioration

- **Ce qui a bien fonctionné :** la remontée en temps réel des modifications de fichiers (`syscheck`), la corrélation des événements `UFW` vers une règle personnalisée (`100100`) et le bannissement temporaire via `firewall-drop` sur `5763`.
- **Tri des alertes et réduction du bruit (faux positifs) :**
  - **Surveillance FIM (`syscheck`) :** ciblage strict sur le répertoire critique `/opt/app-prod` plutôt que sur des répertoires système ou temporaires (`/tmp`, `/var/log`) afin d'éviter le bruit lié aux écritures applicatives courantes.
  - **Détection de scan de ports (`100100`) :** calibrage du seuil de corrélation (`frequency="10"` sur `timeframe="30"` secondes pour une même IP source) afin de distinguer un balayage de ports d'un simple paquet isolé bloqué par `UFW` (`sid: 4100`).
- **Limites du périmètre actuel :** la supervision porte uniquement sur l'endpoint Linux (`ubuntu-hyperv`) au sein d'un réseau privé de laboratoire.
- **Évolutions envisagées :**
  - Ajouter une VM Windows équipée d'un agent Wazuh et de `Sysmon` afin de couvrir la télémétrie Windows (processus, registre, PowerShell).
  - Exporter les alertes critiques vers un canal de notification externe (Slack / webhook / mail) et intégrer des règles au format Sigma.
