# Profils TLS de test publics

Toutes les clés privées de ce répertoire sont des fixtures publiques connues.
Les tests utilisent une racine DER explicite et uniquement le réseau loopback.
Ces certificats restent valides du 1 octobre 2026 au 1 octobre 2030 à 00:00 UTC.

Chaque profil contient `root.der`, `issuer.der`, `leaf.der` et leurs versions PEM,
`leaf_key.pem`, `wrong_key.pem`, `leaf_wrong_host.der` et `leaf_bad_signature.der`.
La racine impose `CA=true`, `pathlen=1` et `keyCertSign` ; l'intermédiaire impose
`CA=true`, `pathlen=0` et `keyCertSign`. Le leaf impose `CA=false`,
`digitalSignature`, `serverAuth`, SAN DNS `localhost` et IP `127.0.0.1`.
OpenSSL ajoute les identifiants SKI/AKI non critiques. Les fixtures ne contiennent
ni certificatePolicies ni nameConstraints ni contraintes de politique à ignorer.

| Profil | Racine → intermédiaire → leaf | Signatures X509 | CertificateVerify TLS 1.3 |
|---|---|---|---|
| p256 | P256 → P256 → P256 | ECDSA/SHA256 | ecdsa_secp256r1_sha256 |
| p384 | P384 → P384 → P384 | ECDSA/SHA384 | ecdsa_secp384r1_sha384 |
| rsa2048 | RSA2048 → RSA2048 → RSA2048 | PKCS1/SHA256 | rsa_pss_rsae_sha256 |
| rsa3072 | RSA3072 → RSA3072 → RSA3072 | PKCS1/SHA384 | rsa_pss_rsae_sha384 |
| rsa4096 | RSA4096 → RSA4096 → RSA4096 | PKCS1/SHA512 | rsa_pss_rsae_sha512 |
| p256_sha384 | P256 → P256 → P256 | ECDSA/SHA384 | ecdsa_secp256r1_sha256 |
| p384_sha256 | P384 → P384 → P384 | ECDSA/SHA256 | ecdsa_secp384r1_sha384 |
| ec_rsa | P256 → P384 → RSA2048 | ECDSA/SHA256 puis SHA384 | rsa_pss_rsae_sha256 |
| rsa_ec | RSA3072 → RSA2048 → P256 | PKCS1/SHA384 puis SHA256 | ecdsa_secp256r1_sha256 |
| ed_ec | Ed25519 → RSA3072 → P384 | Ed25519 puis PKCS1/SHA384 | ecdsa_secp384r1_sha384 |
| ed_rsa | Ed25519 → P256 → RSA4096 | Ed25519 puis ECDSA/SHA256 | rsa_pss_rsae_sha512 |
| rsa_ec_ed | RSA4096 → P384 → Ed25519 | PKCS1/SHA512 puis ECDSA/SHA384 | ed25519 |

Le hash de certificat ECDSA est indépendant de la courbe du signataire. Le schéma
CertificateVerify est sélectionné selon la clé leaf. Le transport des tests fixe
TLS 1.3, AES-128-GCM/SHA256, X25519 et ALPN `http/1.1` pour isoler cette distinction.

## Régénération hors ligne

Depuis la racine du dépôt :

```sh
node sdk/tests/tls_profile_generate.ts
```

Le générateur réutilise les clés figées sous `keys/`, les dates et les numéros de
série fixes. OpenSSL 3.6.2 et `nonce-type:1` produisent les signatures ECDSA
RFC6979 déterministes ; PKCS1 et Ed25519 sont également déterministes. Les CSR
et bases CA temporaires sont supprimés. Chaque commande est bornée à 30 secondes
et 64 Kio de sortie. `ZT_TEST_OPENSSL` sélectionne un exécutable OpenSSL explicite ;
`ZT_TEST_TLS_OUTPUT` sélectionne un autre répertoire de sortie, dont `keys/` doit
contenir les clés figées. `--create-missing-keys` sert uniquement à créer les clés
manquantes initiales et conserve toujours celles déjà présentes.

`manifest.json` fige les 155 fichiers avec taille et SHA256 ainsi que la version
OpenSSL. Son SHA256 est
`3357836df0846fc605f606fca3e525f049a29665b88167ce5af41c150b7162de`.
Une régénération complète dans un répertoire isolé reproduit ces hashes octet pour
octet ; aucun OpenSSL n'est requis pour les tests Zig utilisant `@embedFile`.

## Vérification réseau

```sh
node sdk/tests/tls_profile_smoke.ts
node sdk/tests/tls_profile_cv_smoke.ts
node sdk/tests/tls_profile_network.ts node --addon=zig-out/lib/zigtorrent.node
bun sdk/tests/tls_profile_network.ts bun --addon=zig-out/lib/zigtorrent.node
```

Les deux premiers scripts vérifient les 12 profils avec Node/OpenSSL. Le runner SDK
couvre 60 scénarios par runtime : 12 téléchargements de 40001 octets et 48 rejets
(racine inconnue, SAN incorrect, signature X509 incorrecte, CertificateVerify
incorrect). Les téléchargements vérifient le cycle started/completed/stopped,
l'identité commune tracker/pairs et les compteurs ; completed contrôle les fichiers
après transfert. Les rejets exigent zéro HTTP et aucun fichier de sortie.

Le relais CertificateVerify ne s'active qu'avec ces clés de test. Il utilise
l'événement keylog du serveur Node, déchiffre le record handshake, efface un seul
bit de signature puis ré-encapsule avec AES-GCM. Le runner exige précisément
`CertificateSignatureInvalid` et une mutation, sans accepter `TlsFinishedInvalid`
ou EOF comme preuve. Le relais borne les connexions, records et buffers ; les
messages de ces vols handshake doivent tenir intégralement dans un record.

Une clé privée différente du certificat est refusée par Node/OpenSSL lors de la
configuration du serveur. Ce contrôle est vérifié séparément et ne constitue pas
une preuve réseau SDK de possession d'une autre clé. Les tests n'établissent pas
une conformité PKI publique : magasin système, révocation, AIA/CRL/OCSP, politiques
et nameConstraints restent hors de ce profil de racines explicites.

Références : [paramètre nonce-type OpenSSL](https://docs.openssl.org/3.6/man7/provider-signature/#signature-parameters),
[CertificateVerify TLS 1.3](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.4.3),
[événement keylog Node TLS](https://nodejs.org/api/tls.html#event-keylog-1).
