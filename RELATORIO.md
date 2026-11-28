# Compilar mod nativo no próprio celular: spike (28/11/2026)

## Conclusão

1. **Executar: sim.** O rustc, o lld e o clang do Termux rodam de dentro de um app no POCO, tanto da pasta de
   bibliotecas do próprio APK quanto da pasta de outro APK (um "Starling Compiler" separado).
2. **Compilar: sim.** Um crate pequeno vira dylib em 0,4 a 1,6 s, com cerca de 220 MB de RAM. O Armor HUD compilou
   no celular em **2,2 s e 285 MB**. Antes disso, o celular compilou uma vez o fecho da API de mods (62 crates, std
   incluída): **282 s, com pico de 2,1 GB**.
   - **Ele ainda não abriria no jogo.** 48 dos 54 símbolos Rust que o mod importa batem exatamente com os do mesmo
     build feito no CI.
   - Os 6 que faltam são os internos do alocador e do `rust_begin_unwind`, cujo nome sai da string de versão do
     rustc. A do Termux tem um "(built from a source tarball)" a mais.
   - Com um rustc de string idêntica à do jogo, eles batem também.
3. **Tamanho.**
   - **Compilador:** cerca de 160 MB de download (APK de 97 MB + 60 MB de dados) e cerca de 570 MB instalado.
     Enxugando, dá uns 400 MB.
   - **SDK por build:** só fontes, 58 MB abertos (10 MB em .tar.gz, 6 MB em .tar.xz). Depois da primeira compilação,
     somam-se mais 526 MB de saídas no celular.

**Recomendação:** é viável, mas não vale priorizar agora. Como recurso opcional ("compilar offline"), exige três
coisas: um rustc nosso para Android, um SDK de fontes por build e um APK compilador separado. Os detalhes estão no
fim deste relatório. O servidor continua como caminho padrão.

## Como foi testado

**Aparelho:** POCO `23113RKC6G` (vermeer), SM8550, Android 16 (API 36), 12 GB de RAM (cerca de 4 GB livres na hora),
página de 4 KB.

**APKs de teste.**
- `io.github.juanluci.compilerspike`: targetSdk 35, `extractNativeLibs=true`. Leva rustc 1.100.0, lld 21.1.8 e
  clang 21.1.8 do Termux em `lib/arm64-v8a/` como `libexe_rustc.so`, `libexe_lld.so` e `libexe_clang.so`, mais as
  bibliotecas de que eles precisam.
- `io.github.juanluci.compilerspike.client`: não leva binários e declara `<queries>` para achar o outro APK.
- Os comandos rodam dentro do processo do app via `am instrument` → `ProcessBuilder`, sem abrir tela. O processo fica
  em `u:r:untrusted_app`, com o uid do app e cpuset `/foreground`, com os 8 núcleos.
- Os dois APKs foram **desinstalados** no fim, e `/data/local/tmp` foi limpo.

**CI:** branch órfão `spike-ondevice-compile` em starling-client/starling, com o workflow `spike.yml` (só dispara
nesse branch). Nada foi mexido em horizon-w32, mod-builds ou no Worker. Nada foi compilado no PC.

**Código e logs:** esta pasta (`scripts/`, `device/`, `app/`, `tests/`). Os logs do celular estão em `ci/*.txt`.

## 1. Executar

| Teste | Resultado |
|---|---|
| T1: binários na pasta de bibliotecas do próprio APK | Rodam. `rustc -vV` leva 0,22 s e 66 MB. `lld` e `clang --version` também rodam. |
| T2: app cliente (outro uid) roda os binários da pasta do APK compilador | Roda (`rustc -vV` em 0,05 s) e compilou todos os testes da seção 2. |
| T3: o mesmo rustc copiado para `files/` e executado direto | `Permission denied` (exit 126). É o W^X do Android 10+, como previsto. |
| T4: a cópia em `files/`, executada via `/system/bin/linker64 files/.../rustc` | Roda. |
| T5: executável no APK, bibliotecas (`libLLVM`, `librustc_driver`) em `files/` | Carregam de `files/` (o `/proc/<pid>/maps` confirma). |
| T6: tudo em `files/`, via linker64 + `LD_LIBRARY_PATH` | Roda. |

Detalhes que precisaram de ajuste:
- O instalador só extrai arquivos `lib*.so`. Os três `NEEDED` com versão (`libz.so.1`, `libzstd.so.1`,
  `libxml2.so.16`) foram renomeados e corrigidos com patchelf.
- Os executáveis são chamados por symlinks em `files/spike/bin` (`rustc`, `clang`, `ld.lld`) que apontam para a pasta
  de bibliotecas. O exec pelo symlink funciona, e o lld escolhe o modo pelo nome (`ld.lld`).
- O rustc carrega com `dlopen` uma proc macro compilada no próprio celular, direto de `files/` (teste C2).

T4 a T6 abrem um caminho sem APK nenhum: baixar o compilador para `files/` e rodar pelo linker64. Só o `rustc -vV`
foi testado assim. Quando o rustc chama o clang e o lld, isso também teria de passar pelo linker64, por exemplo com
um gancho de exec como o termux-exec. Isso não foi testado.

## 2. Compilar

| O quê | Tempo (wall) | Pico de RAM | Saída |
|---|---|---|---|
| C1: `tests/hello` como dylib, opt-level 2, std dentro | 0,8 a 1,6 s | 220 MB | 2,0 MB |
| C1b: o mesmo em opt-level 0 | 0,4 a 0,6 s | 216 MB | 2,2 MB |
| C1c: o mesmo com `-C prefer-dynamic` | 0,5 a 0,9 s | 186 MB | 56 KB |
| C2: proc macro compilada no celular | 0,3 a 0,5 s | 175 MB | 632 KB |
| C2: crate que usa essa macro (rustc faz o `dlopen` dela de `files/`) | 0,3 a 0,7 s | 199 MB | 2,1 MB |
| Fecho da API do Armor HUD: 62 crates (54 do alvo, std via build-std; 8 do host: as 3 proc macros, syn, quote...) | **282 s** (crates em série) | **2,09 GB** (um rustc) | +526 MB |
| **Armor HUD** contra esse fecho | **2,2 s** (4,4 s de CPU) | **285 MB** | 506 KB |

As faixas de C1 e C2 juntam duas execuções, uma no app compilador e outra no cliente.

- **Crates mais lentos do fecho:** mod_vocab 89 s, core 29 s, syn 20 s, sunrise_core 18 s, glam 13 s, std 12 s,
  mod_api 11 s.
- **No CI, para comparar:** o mesmo build (fecho + mod, cargo em paralelo, 4 vCPU x86) leva 122 s.
- **Paralelismo:** no celular os crates rodaram um de cada vez. Rodando em paralelo, os 282 s devem cair.

**Como o mod de verdade foi montado.**
- **Origem do SDK:** commit `d0c8db7da97` (sync-sunrise-1), compilado com Rust **1.100.0**, não com o 1.99.1 fixado,
  porque o Termux só tem o 1.100.0.
- **Script:** o mesmo `tools/android_native_sdk.py` (`prepare` + `mods`, perfil `fast`, `-C prefer-dynamic`,
  `-Zbuild-std`, `has-thread-local`, emutls), mas sem compilar o jogo (`sunrise-android`).
- **Registro:** um `RUSTC_WRAPPER` grava cada chamada ao rustc. O `sdk_pack.py` gera um script que o celular repete
  com os mesmos argumentos, o mesmo `-C metadata`, os mesmos cfgs e as mesmas variáveis, trocando só os caminhos.
- **Link:** clang do Termux com os crt e stubs do NDK 28.2 (API 26).

**Prova dos símbolos** (`scripts/elfsyms.py`).
- O `libarmorhud.so` do celular importa 54 símbolos Rust. 48 existem com o mesmo nome nas bibliotecas do mesmo build
  feito no CI (`libmod_api`, `libmod_vocab`, `libsunrise_core`, `libsunrise_mod_runtime`, `libcrc_fast`).
- O mod compilado no próprio CI tem 54 de 54.
- Os 6 que faltam:
  - `__rust_alloc`, `__rust_dealloc`, `__rust_realloc`, `__rust_alloc_zeroed`, `rust_begin_unwind` e
    `__rust_no_alloc_shim_is_unstable_v2`;
  - no celular saem como `_RNvCsfKT04rVeqRs_7___rustc…`, no CI como `_RNvCs5WqGp7zLRnA_7___rustc…`;
  - o rustc tira esse hash da própria string de versão.
- O resto só bateu porque usei `RUSTC_FORCE_RUSTC_VERSION="1.100.0 (0ef1bc386 2026-11-09)"`, que iguala o hash das
  crates.

**Não foi testado:** abrir o mod no jogo de verdade. O APK do jogo é 1.99.1 e o SDK do spike é 1.100.0.

## O que falhou e por quê

1. **Crates do CI recusadas no celular (E0514).**
   - O erro: "found crate `std` compiled by an incompatible version of rustc".
   - O Termux se apresenta como `rustc 1.100.0 (0ef1bc386 2026-11-09) (built from a source tarball)`. O oficial diz
     `rustc 1.100.0 (0ef1bc386 2026-11-09)`. É o mesmo commit.
   - `RUSTC_FORCE_RUSTC_VERSION` não muda essa checagem; ele só mexe no hash dos símbolos.
   - Por isso o celular compilou tudo, std incluída, e o SDK virou só fontes.
2. **Proc macros.**
   - No CI elas são `.so` x86-64, e o rustc do celular precisa carregá-las.
   - O metadado de cada crate cita a macro por um hash que inclui o alvo dela. Por isso as macros (serde_derive,
     bytemuck_derive, sunrise-mod-api-macros) e tudo o que fica acima delas (serde, bytemuck, sunrise_core, mod_vocab,
     mod_api) têm de sair do mesmo rustc com host Android, mesmo com a versão certa.
   - Só a std e as crates sem macro (48 das 68 unidades do build) poderiam vir prontas do CI.
3. **Versão.**
   - O pool do Termux só tem o rust 1.100.0, sem versões antigas, e o Starling fixa o 1.99.1.
   - E mesmo o 1.100.0 do Termux tem a string de versão errada (item 1).
4. **Ajustes no replay** (já resolvidos, nos scripts):
   - o `LD_LIBRARY_PATH` do cargo escondia as bibliotecas do compilador;
   - o `CARGO_MAKEFLAGS` apontava um jobserver que não existe no celular;
   - o dep-info das crates do workspace usa caminho relativo;
   - os `.rs` gerados pelos build scripts traziam o caminho absoluto do runner (`#[path]`), corrigido no celular;
   - o `date` do toybox não tem `%N` e o `/proc/uptime` é fechado para apps (usei o `EPOCHREALTIME` do mksh);
   - as pastas de saída não existiam.
5. **Build scripts.**
   - Não rodaram no celular: o SDK leva as saídas deles prontas do CI.
   - Rodar um build script compilado no celular cai no W^X (T3). Daria com o linker64 (T4), mas não foi testado.
6. **Erro meu.** Um commit levou por engano os artefatos baixados (APK de 92 MB e tar de 57 MB) ao branch do spike.
   Tirei com amend e force-push nesse branch, que é só deste teste.

## Downloads (nome e tamanho)

**Pacotes do Termux** (packages.termux.dev, aarch64), baixados só pelo CI. Total: **203,6 MB**.

| Pacote | Tamanho | Uso |
|---|---|---|
| `rust_1.100.0-1_aarch64.deb` | 128,2 MB | rustc, `librustc_driver` e a std; também traz cargo, rustdoc e a std de mais 3 alvos, que não usei |
| `libllvm_21.1.8-3_aarch64.deb` | 30,7 MB | `libLLVM.so` |
| `clang_21.1.8-3_aarch64.deb` | 30,7 MB | clang como driver do linker (`libclang-cpp.so`) |
| `rust-std-aarch64-linux-android_1.100.0-1_aarch64.deb` | 3,6 MB | — |
| `libcompiler-rt_21.1.8-3_aarch64.deb` | 3,0 MB | `libclang_rt.builtins` |
| `lld_21.1.8-3_aarch64.deb` | 2,8 MB | lld |
| `ndk-sysroot_30_aarch64.deb` | 2,0 MB | não usado; os crt e stubs vieram do NDK do Google |
| `ncurses_…_aarch64.deb` | 0,56 MB | dependência do pacote; nenhum binário precisou dele |
| `libiconv_1.19.1` | 0,56 MB | biblioteca usada |
| `libxml2_2.15.4-1` | 0,44 MB | biblioteca usada |
| `libc++_30` | 0,34 MB | biblioteca usada |
| `zstd_1.6.0` | 0,32 MB | biblioteca usada |
| `liblzma_5.8.4` | 0,19 MB | dependência do pacote; nenhum binário precisou dele |
| `zlib_1.4` | 0,06 MB | biblioteca usada |
| `libffi_3.8.2` | 0,04 MB | biblioteca usada |
| `libandroid-execinfo_0.1-3` | 0,01 MB | biblioteca usada |
| `libandroid-glob_0.6-3` | 0,01 MB | dependência do pacote; nenhum binário precisou dele |

**No runner do CI:**
- NDK 28.2.13676358 (sdkmanager);
- Rust 1.100.0 oficial com `rust-src` (rustup);
- cargo-ndk 3.5.4;
- dependências do crates.io do fecho da API;
- `arismoko/sunrise-ports` (clone raso, pasta `armorhud`).

**No PC** (artefatos do CI; tudo apagado no fim, ficaram só os logs, 1,6 MB):
- `compilerspike.apk`: 97,0 MB;
- `compilerspike-client.apk`: 12,7 KB;
- `data.tar.gz`: 60,2 MB;
- `sdk.tar.gz` em quatro versões, conforme o teste evoluía: 247,2 MB, 248,0 MB, 37,7 MB e 37,3 MB;
- relatórios pequenos.

**No celular** (tudo removido no fim):
- os dois APKs;
- `data.tar.gz` (60 MB) nos dois apps;
- `sdk.tar.gz` nas quatro versões acima.

## 3. Tamanho

**Pacote do compilador, como testado.**

| Parte | Aberto | Compactado |
|---|---|---|
| `libLLVM.so` | 137,5 MB | 42,4 MB |
| `librustc_driver` | 83,3 MB | 30,3 MB |
| `libclang-cpp.so` (só para o clang servir de driver do linker) | 63,0 MB | 20,1 MB |
| lld | 6,3 MB | 2,2 MB |
| outras (libc++, libxml2, iconv, zstd, z, ffi, execinfo) | 4,6 MB | ~1,7 MB |
| **Total em `lib/arm64-v8a`** | **294,7 MB** | **APK de 97,0 MB** |
| sysroot: std do aarch64 (Termux) | 166,3 MB | |
| pasta de recursos do clang (só os builtins são usados: 0,4 MB) | 33,8 MB | |
| crt e stubs do NDK (API 26) | 0,9 MB | |
| **Dados (`data.tar.gz`)** | **201 MB** | **60,2 MB** |

- **Instalado:** o APK fica em `/data/app` (97 MB), mais as bibliotecas extraídas (281 MB) e os dados (192 MB):
  cerca de 570 MB.
- **Enxugado:** dá cerca de 400 MB instalados e uns 130 MB de download. Para isso:
  - levar só os builtins da pasta de recursos do clang;
  - tirar o clang e linkar direto com o lld (–63 MB), o que não foi testado e exigiria passar os crt à mão;
  - tirar da sysroot o que o host não usa.

**SDK por build, como testado (só fontes).**
- **Tamanho:** 58 MB abertos, 9,7 MB em .tar.gz e 6,0 MB em .tar.xz, mais o plano de chamadas (372 KB).
- **Conteúdo:**
  - rust-src: 22 MB;
  - fontes do crates.io: 19 MB;
  - crates do jogo com as saídas dos build scripts: 15 MB (6 MB são saídas);
  - pedaços do NDK: 2 MB.
- **O que muda a cada build:** rust-src e crates.io só mudam com o Rust ou o Cargo.lock. O que muda por build são
  basicamente as crates do jogo: uns 15 MB, 3 MB compactados.
- **Depois da primeira compilação:** mais 526 MB de saídas no celular (494 MB do alvo, 32 MB do host). Guardando só
  `.rmeta` e `.so`, deve encolher bastante; não medi.

**SDK com crates prontas.** Com um rustc de versão idêntica, o CI poderia mandar a std e as crates sem macro já
compiladas. Isso economiza parte dos 282 s, mas essas saídas pesavam 312 MB no perfil `fast`. Só fontes é a melhor
troca.

## Recomendação

Vale como recurso **opcional** (offline, ou para fugir do limite de 100 por dia), **não como prioridade**. O
servidor continua como padrão. Para virar recurso:

1. **Um rustc nosso com host Android**, da mesma versão fixada do Starling (hoje 1.99.1).
   - A string de versão tem de ser idêntica à oficial, sem o "(built from a source tarball)". Isso se resolve com a
     receita do Termux no CI, ajustando a descrição da versão.
   - Leva horas de CI a cada troca de Rust.
   - Sem isso, nenhum mod compilado no celular abre no jogo (os 6 símbolos acima).
2. **Um APK "Starling Compiler" separado e opcional.** Funciona (T2), com download de cerca de 100 a 130 MB e 400 a
   570 MB instalados. O Starling acha a pasta dele com `<queries>`.
   - Alternativa sem segundo APK: baixar para `files/` e rodar pelo linker64 (T4 a T6). Falta embrulhar os execs
     internos do rustc.
3. **SDK por build gerado no CI**, como `sdk_pack.py`: fontes, saídas dos build scripts e o plano de chamadas, cerca
   de 6 a 10 MB.
   - O celular compila o fecho uma vez por build: cerca de 5 min no SM8550 e 2,1 GB de RAM.
   - Depois disso, cada mod sai em segundos.
4. **Não coberto neste spike:**
   - mods com dependências próprias do crates.io (seriam resolvidas no CI, no plano);
   - mods com `build.rs` próprio (W^X; daria via linker64);
   - mods com `[native.*]` (mixins).
5. **Rodar num foreground service.** Em segundo plano, o Android prende o processo nos núcleos pequenos.

**Requisitos mínimos de aparelho** (estimativa a partir deste teste):
- arm64-v8a;
- **6 GB de RAM total** (o pico de um único rustc foi de 2,1 GB); 8 GB recomendado;
- **cerca de 1,2 GB livres** (compilador 0,4 a 0,6 GB + SDK e saídas 0,6 GB).

Num SoC bem mais fraco que o SM8550, espero o fecho entre 3 e 5 vezes mais lento (15 a 25 min na primeira vez) e o
mod em 5 a 10 s. Isso é estimativa: só testei no POCO.

## Como repetir

- **CI:** um push em `spike-ondevice-compile` gera os artefatos `apks`, `sdk`, `apk-report` e `sdk-report`.
- **Celular:**
  - instalar os APKs;
  - mandar `data.tar.gz` e `sdk.tar.gz` para `files/spike` com
    `adb shell "run-as PKG sh -c 'cd files && tar xzf -' < /data/local/tmp/X"`;
  - rodar os testes com `device/phone.sh`:
    - `host 'sh spike/device/exec.sh'`;
    - `host 'sh spike/device/compile.sh'`;
    - `host 'FORCE_VERSION="1.100.0 (0ef1bc386 2026-11-09)" sh spike/device/mod.sh sdk'`, depois o mesmo com `… mod`.
- **Símbolos:** `python scripts/elfsyms.py check MOD.so LIBS...`.
