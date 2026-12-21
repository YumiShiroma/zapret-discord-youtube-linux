# zapret-discord-youtube — Linux-порт

Нативный Linux-порт репозитория [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube).
Windows-файлы (`.bat`, `service.bat`, `winws2.exe`, WinDivert, PowerShell-утилиты) сохранены без изменений,
а рядом добавлена Linux-реализация, которая использует **те же стратегии, Lua-скрипты, blob-файлы и списки Flowseal**.

## Чем отличается от Windows-версии

| | Windows (Flowseal) | Этот Linux-порт |
|---|---|---|
| Движок | `winws2.exe` (zapret2) | `nfqws2` из [bol-van/zapret2](https://github.com/bol-van/zapret2) |
| Перехват пакетов | WinDivert | `nftables` (основной) или `iptables` (резервный) + NFQUEUE |
| Стратегии | `.bat`-файлы в корне | те же `.bat`-файлы, парсятся `service.sh` |
| Автозапуск | Службы Windows | systemd (`zapret-discord-youtube.service`) |
| Меню/управление | `service.bat` | `./service.sh` |
| Конфигурация | реестр/services | `conf.env` + `utils/*.enabled` |
| Зависимости | встроенные `.exe`/`.dll` | `nfqws2` скачивается скриптом с проверкой SHA256 |

Стратегии Windows-версии **не переписываются вручную**: `.bat`-файл разбирается, Windows-переменные
(`%BIN%`, `%LISTS%`, `%LUA%`, `%GameFilterTCP%`, `%YoutubeWSOptions%` и т.д.) подставляются,
WinDivert-опции (`--wf-*`) убираются, остальные аргументы передаются в `nfqws2` как есть.
Порты из `--wf-tcp-out` / `--wf-udp-out` используются для правил NFQUEUE.

> Важно: перед запуском Linux-порта удалите/остановите старый адаптер `zapret-discord-youtube-linux`
> (`~/Apps/zapret-discord-youtube-linux`), иначе два обхода будут конфликтовать:
> ```bash
> cd ~/Apps/zapret-discord-youtube-linux && ./service.sh service remove
> ```

## Требования

- Linux с systemd (проверено на CachyOS/Arch, x86_64);
- `nftables` (рекомендуется) или `iptables`;
- `bash`, `curl`, `tar`, `sha256sum` (coreutils), `grep`/`sed`/`awk`;
- root/sudo для запуска `nfqws2` и установки правил файрвола.
- Для YouTube и Discord по-прежнему нужен **Secure DNS (DoH)** в браузере/системе — как и в Windows-версии.

```bash
# CachyOS / Arch
sudo pacman -S --needed nftables curl tar
```

## Быстрый старт

```bash
cd ~/Projects/zapret-discord-youtube

# 1. Скачать nfqws2 (bol-van/zapret2 v1.0.9) с проверкой SHA256
./service.sh download-deps --default

# 2. Проверить, что все .bat-стратегии корректны для nfqws2 (root не нужен)
./service.sh strategy validate

# 3. Открыть интерактивное меню
./service.sh
```

В меню:

1. **Установить/переустановить службу** — выбрать стратегию, создать и запустить systemd-службу.
2. **Удалить службу** — остановить, отключить автозагрузку, очистить файрвол и правила.
3. **Проверить статус** — служба, процесс `nfqws2`, выбранная стратегия, Game Filter/YouTube WS/IPSet.
4. **Game Filter** — `disabled` / `all` / `tcp` / `udp` + изменение диапазонов портов.
5. **IPSet Filter** — `loaded` (по `lists/ipset-all.txt`) / `none` (только домены) / `any` (любой IP).
6. **Авто-проверка обновлений** — вкл/выкл флаг `utils/check_updates.enabled`.
7. **YouTube WS** — `disabled` / `ws-fake` / `ws-disorder` / `ws-disorder2`.
8. **Заменить активные фейки** — замена `ACTIVE_DISCORD_UDP.bin` / `ACTIVE_GAME_UDP.bin` из `bin/*.bin`.
9. **Выбрать стратегию** — записывает `strategy=...` в `conf.env`.
10. **Обновить список IPSet** — скачивает `.service/ipset-service.txt` из Flowseal.
11. **Обновить hosts** — управляемый блок в `/etc/hosts` (с резервной копией `/etc/hosts.zapret.bak`).
12. **Проверить обновления** — сравнение с версией Flowseal на GitHub.
13. **Обновить зависимости** — `nfqws2` (рекомендованный/последний) или стратегии/Lua из Flowseal.
14. **Диагностика** — проверка `nfqws2`, Lua, списков, модулей ядра, nftables, DNS, прокси, конфликтов.
15. **Тесты стратегий** — проверка по `utils/targets.txt` (требует остановленной службы и root).
16. **Разовый запуск (foreground)** — запуск без установки службы, Ctrl+C для остановки.

## Команды CLI

```bash
./service.sh                                  # интерактивное меню
./service.sh run -s "general (ALT).bat" -i any   # разовый запуск
./service.sh run --config conf.env            # запуск по конфигу
./service.sh kill                             # остановить и очистить файрвол

./service.sh service install "general (ALT).bat"
./service.sh service install                  # стратегия из conf.env
./service.sh service status
./service.sh service restart
./service.sh service remove

./service.sh config show
./service.sh config init "general (ALT).bat"
./service.sh config set strategy "general (ALT).bat"
./service.sh config set interface any
./service.sh config set firewall_backend auto # auto | nftables | iptables

./service.sh strategy list
./service.sh strategy validate                # все стратегии
./service.sh strategy validate "general (ALT)"

./service.sh game-filter status
./service.sh game-filter all
./service.sh game-filter tcp
./service.sh game-filter range tcp 1024-1934,1936-65535
./service.sh youtube-ws ws-disorder
./service.sh ipset loaded                     # loaded | none | any
./service.sh ipset update
./service.sh hosts update
./service.sh updates check
./service.sh fakes list
./service.sh fakes replace 1 quic_initial_4pda_to.bin

./service.sh diagnostics
./service.sh test "general (ALT).bat"
./service.sh test all                         # долго: запускает и проверяет все стратегии
./service.sh download-deps --default
./service.sh download-deps -z v1.0.9 -s main # обновить nfqws2 и стратегии Flowseal
```

## Конфигурация (`conf.env`)

```ini
interface=any
firewall_backend=auto
strategy=general (ALT).bat
```

- `interface` — интерфейс (`any` — все, кроме loopback; можно указать `eth0`, `wlan0` и т.п.).
- `firewall_backend` — `auto`, `nftables` или `iptables`.
- `strategy` — имя `.bat`-файла из корня репозитория или `custom-strategies/`.
- `utils/game_filter.enabled`, `utils/youtube_ws.enabled` — настройки в том же формате, что и в Windows-версии.
- После изменения настроек/стратегии перезапустите службу: `./service.sh service restart`.

## Как это работает

1. `service.sh` читает `conf.env` и выбранную `.bat`-стратегию.
2. `%BIN%`, `%LISTS%`, `%LUA%` и параметры GameFilter/YouTube WS подставляются в аргументы команды.
3. Все нужные файлы (`nfqws2`, `bin/*.bin`, `lists/`, `lua/`) копируются в `/tmp/zapret-discord-youtube-<uid>/`
   с правами на чтение для всех: `nfqws2` после сброса привилегий не может читать каталоги с правами `700`
   (например, домашний каталог).
4. `nfqws2` запускается с `--qnum=220`, `--fwmark=0x40000000`.
5. `nftables` (таблица `inet zapret_discord_youtube`) или `iptables` (цепочки `ZAPRET_POST`/`ZAPRET_PRE` в `mangle`)
   отправляет первые пакеты выбранных портов в NFQUEUE; пакеты с меткой `nfqws2` не перехватываются.
6. systemd-служба `zapret-discord-youtube.service` запускает `./service.sh daemon` с `conf.env`.

## systemd и логи

```bash
systemctl status zapret-discord-youtube
journalctl -u zapret-discord-youtube -n 100 --no-pager
```

Unit-файл: `/etc/systemd/system/zapret-discord-youtube.service`.

### Где хранятся файлы

- Стратегии, Lua, blob-файлы и списки лежат в репозитории (`*.bat`, `lua/`, `bin/`, `lists/`).
- `Update IPSet List` обновляет `lists/ipset-all.txt` в репозитории. Если служба уже запущена,
  перезапустите её (`./service.sh service restart`), потому что `nfqws2` читает списки при старте.
- `Update Hosts File` изменяет системный `/etc/hosts` (управляемый блок ниже метки
  `# >>> zapret-discord-youtube >>>`, резервная копия `/etc/hosts.zapret.bak`). Перезапуск zapret не нужен.
- Перед каждым запуском/тестом `nfqws2`, `bin/*.bin`, `lua/` и `lists/` копируются в
  `/tmp/zapret-discord-youtube-<uid>/`. Это **не отдельное хранилище**, а runtime-копия:
  `nfqws2` сбрасывает привилегии и не может читать домашний каталог с правами `700`.
  Копия всегда создаётся заново из файлов репозитория, в логах `nfqws2` видны именно пути `/tmp/...`.
  Логи `nfqws2` при `./service.sh test` по умолчанию скрыты; показать их: `ZAPRET_TEST_VERBOSE=1 ./service.sh test ...`.

### Как проверяются стратегии (`./service.sh test`)

1. Проверяется, что служба `zapret-discord-youtube` сейчас не активна (два `nfqws2` на одной очереди конфликтуют).
2. Из `conf.env` берутся те же `interface` и `firewall_backend`, что использует служба.
3. Перед каждой стратегией `prepare_runtime` заново копирует из репозитория `bin/nfqws2`, `bin/*.bin`, `lua/*.lua`,
   `lists/*` в `/tmp/zapret-discord-youtube-<uid>/` (для запуска от обычного пользователя это `-1000`,
   для systemd-службы от root — `-0`).
4. Парсер `.bat` подставляет именно этот runtime-префикс в `%BIN%`, `%LISTS%`, `%LUA%` и в параметры
   YouTube WS; `nfqws2` запускается с `--chdir=<runtime>`.
5. Проверяются цели из `utils/targets.txt`: HTTP через `curl` (статус 2xx/3xx) и ping. `/etc/hosts`
   при этом общий системный, поэтому обновление hosts действует и на тесты, и на службу.
6. После каждой стратегии `nfqws2` останавливается, правила файрвола очищаются. Тесты запускают движок
   напрямую (без systemd), поэтому проверяют стратегию/списки/файрвол, но не автозапуск службы.

Содержимое файлов в `/tmp/zapret-discord-youtube-1000` (тесты) и `/tmp/zapret-discord-youtube-0`
(служба) одинаково, потому что обе копии создаются из одного каталога репозитория; отличается только
абсолютный префикс пути, который `nfqws2` получает в аргументах.

## Обновление

- Зависимый бинарник: `./service.sh download-deps -z v1.0.9` (или `-z latest`).
- Стратегии/Lua/blob-файлы Flowseal: `./service.sh download-deps -s main` (или другой тег/коммит).
  Пользовательские списки `lists/*-user.txt` и `lists/ipset-all.txt` при этом не перезаписываются.
- `./service.sh strategy validate` после обновления — проверить совместимость новых стратегий с `nfqws2`.

## Решение проблем

- `./service.sh diagnostics` — быстрая проверка окружения.
- Запуск в терминале без службы: `./service.sh run -s "general.bat"` (видны логи `nfqws2`, Ctrl+C — остановка).
- Если стратегия не работает — попробуйте другие (`ALT`, `FAKE TLS AUTO`, `SIMPLE FAKE` и т.д.)
  или `./service.sh test all`.
- `nfqws2 завершился сразу` — проверьте `./service.sh strategy validate` и запуск `run` в терминале.
- Конфликт со старым адаптером: `systemctl status zapret_discord_youtube.service` должен быть неактивен.
- Для игр/приложений с `Game Filter`: после переключения перезапустите службу.
- YouTube/Discord не открываются — включите Secure DNS (DoH), например `https://dns.google/dns-query`.

## Лицензия

MIT — как у исходного проекта Flowseal. Сторонние компоненты (`zapret2`, `nfqws2`, Lua-скрипты Flowseal)
распространяются под их собственными лицензиями.
