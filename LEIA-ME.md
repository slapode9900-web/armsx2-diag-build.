# ARMSX2 Diag pelo GitHub Actions (tudo pelo celular)

Versão **experimental de diagnóstico**, não a Performance Edition. Ela só adiciona o botão "Run diagnostic" na tela Sobre. Nenhum código nativo é alterado.

**Estado:** o workflow nunca rodou de verdade (não consigo executar o GitHub Actions daqui). Foram testados: YAML válido, patch aplicado sobre o original com tolerância zero, árvore resultante idêntica ao `src_diag` auditado, trecho de verificação em bash, checagem de pré-requisitos dos scripts. A compilação em si é a primeira prova real.

## Arquivos (todos neste pacote)
Na raiz do repositório novo (enviar como arquivos): `armsx2-diag.patch`, `build-diag-apk.sh`, `verify-diag-apk.sh`, `tree-fingerprint.txt`, `tree-manifest.sha256.gz`, `SHA256SUMS.txt`.
Colar no editor do GitHub: `build-diag.yml` (vira `.github/workflows/build-diag.yml`).

## Passo a passo
1. **Baixe os 7 arquivos** deste chat para o celular.
2. Entre em github.com (navegador). Toque em **+ → New repository**. Nome: `armsx2-diag-build`. Marque **Public** (sem segredos no repositório; as execuções em repositório público não gastam a cota de minutos). Crie.
3. **Add file → Upload files**. Selecione os 6 arquivos da raiz (patch, 2 scripts, fingerprint, manifest, SHA256SUMS). **Commit changes**.
   Envie como arquivos, não cole o texto do patch: colar pode apagar espaços e corromper o patch (o workflow detecta isso com `SHA256SUMS.txt`).
4. **Add file → Create new file**. No campo do nome digite `.github/workflows/build-diag.yml` (as barras criam as pastas). Cole o conteúdo de `build-diag.yml`. **Commit changes**.
5. Aba **Actions**. Se pedir, habilite os workflows. Escolha **Build ARMSX2 Diag APK → Run workflow** (deixe `pgo = optimize` e `skip_tree_check` desligado) → **Run workflow**.
6. Abra a execução. O **Summary** mostra o relatório de compilação, o SHA-256 e a verificação. O tempo total não foi medido; o limite do job é 330 minutos.
7. Quando terminar, em **Artifacts** baixe `armsx2-diag-apk` (um zip com o APK e o `.sha256`). Extraia pelo app Arquivos.
8. **Não instale ainda.** Me envie o Summary (ou o artifact `armsx2-diag-reports`) para conferirmos antes. A instalação é sempre manual e o app aparece como "ARMSX2 Diag", ao lado do original (`com.armsx2.diag`).

## O que o workflow faz
Baixa `ARMSX2/ARMSX2` no commit exato `1e0baabf5db7…` (tag 2.9.6) → aplica o patch → prova que a árvore é idêntica ao `src_diag` auditado (13.282 arquivos) → instala JDK 21, SDK, NDK 29.0.14206865, CMake 3.31.6 e o alvo Rust Android → roda `build-diag-apk.sh` e `verify-diag-apk.sh` → publica APK, SHA-256 e relatórios.

## Dependências
| Item | De onde vem | Obtível no Actions? |
|---|---|---|
| JDK 21 | `actions/setup-java` | Sim |
| Android SDK, NDK, CMake | `setup-android` + `sdkmanager` | Sim |
| Gradle 9.4.1, AGP, Kotlin, Compose | wrapper + Maven Central / Google | Sim |
| Rust (librashader) | já na imagem do runner + `rustup target add` | Sim |
| Deps do shaderc | `git-sync-deps` (github.com) | Sim |
| librashader | commit fixado baixado do GitHub na configuração | Sim |
| WebRTC | Maven Central | Sim |
| ANGLE e androidx.graphics.path | já no repositório | Sim |
| **SDK do Discord** | privado (o CI do projeto usa os segredos `DISCORD_SDK_URL`/`TOKEN`) | **Não** |

"Sim" significa que o CI oficial do projeto obtém por esse mesmo caminho; não pude confirmar rodando aqui.

**O único impedimento ao build idêntico ao original é o SDK do Discord.** Sem ele, `libarmsx2_discord.so` e `libdiscord_partner_sdk.so` ficam de fora e a integração com o Discord não existe neste APK. Isso não afeta o diagnóstico de topologia. O relatório lista as bibliotecas realmente empacotadas.

## Se algo falhar
Veja qual passo ficou vermelho e baixe `armsx2-diag-reports` (sempre publicado).
- **Prove the tree...**: o log lista as primeiras diferenças. Me envie. Só use `skip_tree_check` se eu disser.
- **Build falhou com PGO**: rode de novo com `pgo = none`.
- **cargo / librashader**: me envie o log; o librashader é opcional para o diagnóstico.

## Segurança e reversão
- Sem segredos, sem chaves no repositório, só `contents: read`. A chave de assinatura é de depuração, gerada no runner e descartada. Cada execução gera uma chave nova, então um APK de outra execução não atualiza por cima: desinstale antes.
- Os artifacts ficam 14 dias. Em repositório público, qualquer usuário logado no GitHub pode baixá-los.
- Se redistribuir o APK, a GPLv3 exige oferecer o código-fonte correspondente; o commit fixado mais o patch cumprem isso (não é aconselhamento jurídico).
- Reverter: apague o repositório (Settings → Danger Zone) ou só o workflow. Nada muda no celular nem no `src_patched`.
