Real PUBLIC Rocky 10 key files, TAKEN FROM THE RPMs (not from a machine's folder), for the L13 tests (reviewer-b 204fc0a3; maintainer-a's download grant 9a424a10, 20 Nov 2026). PUBLIC KEYS ONLY.
The chain (PROVENANCE-RECEIPT.txt is its receipt): https to dl.rockylinux.org, curl --proto =https --tlsv1.2 -fsS --max-redirs 0; for each repository repomd.xml and repomd.xml.asc, gpgv against the v4
Rocky 10 block (fingerprint FC226859C0860BF0DDB95B085B106C736FEDFC85) verified BEFORE anything else was opened; primary.xml.gz checked against repomd.xml; each RPM checked against primary.xml; the RPM
UNPACKED (rpm2cpio | cpio), never installed.
 RPM-GPG-KEY-Rocky-10.two-block   = etc/pki/rpm-gpg/RPM-GPG-KEY-Rocky-10 of rocky-gpg-keys-10.3-1.0.el10.noarch (pub 10.3; RPM sha256 ac04583b2e8ef61168aca47068f6bf2f3f259c1212f64cce732466e2335ebfc9) AND of
                                    rocky-gpg-keys-10.2-1.2.el10.noarch (vault 10.2; RPM sha256 772f3b15eb2499c29a2eac8629833794a0e924ddb36f976257ce7d03305d256a): the SAME BYTES in both (file sha256
                                    7f517e9ca329b042228e9a35e74e1b260513ed9c786d5ebcc459e623855f2831, 18,586 bytes): block 1 a v4 primary key (525 bytes, FC226859...), block 2 a v6 primary key (2,659 bytes).
 RPM-GPG-KEY-Rocky-10.one-block   = the file of the OLDER build rocky-gpg-keys-10.2-1.1.el10.noarch (vault 10.2; RPM sha256 a9a6a3709fd98766b90e04d9b3f99b52d75ad0f79c457da37c072292ab36b92c): ONE v4 block, 1,688
                                    bytes, sha256 be8c4f070b696e64d8ce40e59a95a57e8b5c776f0015c2fd64e14b896622bdb4 (byte-identical to the first block of the two-block file with its newline; compared by cmp).
 RPM-GPG-KEY-Rocky-10-Testing     = etc/pki/rpm-gpg/RPM-GPG-KEY-Rocky-10-Testing of all three RPMs (the same bytes in all three: sha256 3df6ae83a66b5949e8a33c3b969a8e82a6d3167ff368528a0a771db8bb531129, 1,700 bytes): one v4 key (525 bytes,
                                    fingerprint BFAE243EDEF0530191A226314C360B7022B7FA33), not pinned by the installer.
 RPM-GPG-KEY-Rocky-10.v6-only     = DERIVED: the second block of the two-block file alone (a v6 primary key and no v4 key), which the installer must refuse (sha256 424d6550...).
SHA256SUMS pins the four files; the tests refuse to run if one differs.
