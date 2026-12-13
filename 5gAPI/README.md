# Zabbix · Monitoramento de células 5G via API web

**External check** do Zabbix que coleta métricas de células 5G direto do endpoint `main-getData.php` do painel web do equipamento e devolve o valor mais recente para o item.

- Funciona como external check no **Zabbix Server ou Proxy**
- Aceita os parâmetros separados (formato do Zabbix) ou em uma única string CSV (teste manual)
- Sempre devolve um número: em caso de falha devolve `0` e registra o motivo no log
- A chave de autenticação **não aparece nos logs**

```
Zabbix Server/Proxy ──► 5g_monitor-API.sh ──HTTPS POST──► https://HOST/INSTANCE/main-getData.php
                               │                                    │
                               │◄──── resposta com bloco  $c_={...}; ┘
                               └──► extrai DATA[ID] → último valor → item do Zabbix
```

## Sumário

- [Como funciona](#como-funciona)
- [Requisitos](#requisitos)
- [Instalação](#instalação)
- [Configuração no Zabbix](#configuração-no-zabbix)
- [Configuração opcional](#configuração-opcional)
- [Teste manual](#teste-manual)
- [Solução de problemas](#solução-de-problemas)

## Como funciona

O script recebe 5 parâmetros:

| Parâmetro  | Descrição                                                              | Exemplo            |
|------------|------------------------------------------------------------------------|--------------------|
| `ID`       | Identificador da célula no equipamento                                 | `101`              |
| `INSTANCE` | Caminho da instância no painel web (`https://HOST/INSTANCE/...`)       | `painel`           |
| `HOST`     | Endereço (IP ou nome) do painel web                                    | `10.0.0.10`        |
| `DATA`     | Nome da métrica a coletar, como aparece na resposta da API             | `rsrp`             |
| `KEY`      | Chave de autenticação da API (`ip_auth_key`)                           | *(secreta)*        |

Com esses dados, o script:

1. Faz um `POST` em `https://HOST/INSTANCE/main-getData.php` pedindo o histórico da métrica `DATA` para a célula `ID`.
2. Procura na resposta o bloco JavaScript `$c_={...};` (aceita também `$C_`, inclusive quando vem quebrado em várias linhas).
3. Lê o JSON e pega a lista `DATA → ID`.
4. Devolve o **último valor** da lista. Se o último elemento for um flag `0`/`1`, devolve o penúltimo.

| Situação                                  | Retorno | Registro no log                                       |
|-------------------------------------------|---------|-------------------------------------------------------|
| Valor encontrado                          | o valor | —                                                     |
| Parâmetros faltando                       | `0`     | `PARAMETROS_INVALIDOS`                                |
| Sem resposta (timeout, rota, DNS, TLS)    | `0`     | `CURL_VAZIO` (com a chave mascarada)                  |
| Resposta sem o bloco `$c_`                | `0`     | `NAO_ACHEI_BLOCO_$C_` + resposta salva para análise   |
| Métrica ou célula inexistente na resposta | `0`     | —                                                     |

> Como a falha devolve `0`, um valor zerado pode significar "sem coleta". Veja [Solução de problemas](#solução-de-problemas) para criar um alerta que diferencie os dois casos.

## Requisitos

- Zabbix Server ou Proxy (testado com o formato de external check do Zabbix 6.x/7.x)
- `bash`, `curl` e `python3` no servidor que executa o check
- Acesso HTTPS do Zabbix ao painel web do equipamento
- A chave de autenticação (`ip_auth_key`) da API do painel

## Instalação

No Zabbix Server, ou no Proxy que monitora o host:

```bash
# 1. Descubra a pasta de external scripts (o padrão é /usr/lib/zabbix/externalscripts)
grep -E '^ExternalScripts' /etc/zabbix/zabbix_server.conf /etc/zabbix/zabbix_proxy.conf 2>/dev/null

# 2. Copie o script
sudo cp 5g_monitor-API.sh /usr/lib/zabbix/externalscripts/
sudo chown root:zabbix /usr/lib/zabbix/externalscripts/5g_monitor-API.sh
sudo chmod 750 /usr/lib/zabbix/externalscripts/5g_monitor-API.sh

# 3. Confira as dependências
command -v curl python3
```

### Timeout (importante)

O script pode levar até ~10 segundos quando o equipamento demora a responder: são 3 tentativas dentro de um teto de 10 s. O timeout padrão do Zabbix é **3 segundos**. Se não for ajustado, o item fica como **não suportado** por timeout.

- **Zabbix 7.0 ou mais novo:** defina o **Timeout** do item como `15s` (veja abaixo).
- **Zabbix 6.x:** aumente `Timeout=15` no `zabbix_server.conf` (ou no `zabbix_proxy.conf`) e reinicie o serviço:
  ```bash
  sudo sed -i 's/^#\? *Timeout=.*/Timeout=15/' /etc/zabbix/zabbix_server.conf
  sudo systemctl restart zabbix-server
  ```

## Configuração no Zabbix

### 1. Macros no host (ou no template)

Em **Data collection › Hosts › (seu host) › Macros**:

| Macro          | Valor               | Tipo                         |
|----------------|---------------------|------------------------------|
| `{$API_HOST}`  | `10.0.0.10`         | Text                         |
| `{$INSTANCE}`  | `painel`            | Text                         |
| `{$API_KEY}`   | sua chave da API    | **Secret text** (oculta)     |

> Use **Secret text** para a `{$API_KEY}`. Assim a chave não aparece na interface nem nas exportações.

### 2. Item

| Campo              | Valor                                                                 |
|--------------------|-----------------------------------------------------------------------|
| Name               | `Célula 101 - RSRP`                                                   |
| Type               | **External check**                                                    |
| Key                | `5g_monitor-API.sh[101,{$INSTANCE},{$API_HOST},rsrp,{$API_KEY}]`      |
| Type of information| **Numeric (float)**                                                   |
| Update interval    | `1m`                                                                  |
| Timeout (7.0+)     | `15s`                                                                 |

Crie um item para cada combinação de célula (`ID`) e métrica (`DATA`) que quiser acompanhar. Com muitas células, vale transformar o item em um **protótipo de LLD**, usando macros como `{#CELL_ID}` no lugar do ID.

### 3. Conferir

Em **Monitoring › Latest data**, filtre pelo host. O valor deve aparecer após o primeiro intervalo. Se o item ficar **não suportado**, passe o mouse no ícone de erro para ver o motivo.

## Configuração opcional

O Zabbix não repassa variáveis de ambiente para external checks. Por isso, as opções ficam em um arquivo, que só precisa existir se você quiser mudar algum padrão:

```bash
sudo cp 5g_monitor_api.conf.example /etc/zabbix/5g_monitor_api.conf
sudo nano /etc/zabbix/5g_monitor_api.conf
```

| Opção             | Padrão                                      | Para que serve                                                           |
|-------------------|---------------------------------------------|--------------------------------------------------------------------------|
| `INTERFACE`       | *(vazio)*                                   | Força a saída por uma interface (ex.: `ens18`) quando o equipamento só é alcançado por ela |
| `INSECURE`        | `1`                                         | `1` aceita o certificado autoassinado do painel; `0` valida o HTTPS      |
| `CONNECT_TIMEOUT` | `5`                                         | Tempo máximo para conectar, em segundos                                  |
| `MAX_TIME`        | `10`                                        | Tempo máximo total da coleta. O Timeout do Zabbix deve ser maior         |
| `RETRIES`         | `2`                                         | Novas tentativas em caso de falha                                        |
| `LOG`             | `/tmp/5g_monitor_api.log`                   | Log de falhas                                                            |
| `LAST`            | `/tmp/5g_monitor_api_last_response.txt`     | Última resposta inválida, para análise                                   |

## Teste manual

Rode como o usuário `zabbix`, que é quem executa o check:

```bash
# Formato com argumentos separados (igual ao Zabbix)
sudo -u zabbix /usr/lib/zabbix/externalscripts/5g_monitor-API.sh 101 painel 10.0.0.10 rsrp 'SUA_CHAVE'

# Formato CSV em uma string
sudo -u zabbix /usr/lib/zabbix/externalscripts/5g_monitor-API.sh '101,painel,10.0.0.10,rsrp,SUA_CHAVE'
```

Na tela do item, o botão **Test › Get value** executa o check pelo Zabbix e mostra o resultado na hora.

> Ao testar na linha de comando, a chave fica no histórico do shell. Limpe com `history -d <número>` ou digite um espaço antes do comando (com `HISTCONTROL=ignorespace`).

## Solução de problemas

**O item retorna sempre 0**
Veja o log: `tail -20 /tmp/5g_monitor_api.log`.
- `CURL_VAZIO`: o servidor não alcança o painel. Teste com `curl -vk https://HOST/INSTANCE/main-getData.php` e confira rota, firewall e a interface (`INTERFACE`).
- `NAO_ACHEI_BLOCO_$C_`: o painel respondeu, mas sem os dados. Abra `/tmp/5g_monitor_api_last_response.txt`. Normalmente é chave inválida ou expirada, ou um `INSTANCE` errado.
- Nada no log: a resposta veio, mas a métrica `DATA` ou a célula `ID` não existe nela. Confira o nome exato da métrica, respeitando maiúsculas e minúsculas.

**O item fica "não suportado" com timeout**
Aumente o Timeout (veja [Timeout](#timeout-importante)). Ele precisa ser maior que o `MAX_TIME` do script.

**Erro "Permission denied" ou "not found"**
O script precisa estar na pasta `ExternalScripts`, com permissão de execução para o grupo `zabbix`. O `python3` e o `curl` precisam estar no PATH do usuário `zabbix`.

**Diferenciar "valor zero" de "falha de coleta"**
Crie um trigger que avise quando o valor ficar em zero por tempo demais, por exemplo `max(/HOST/5g_monitor-API.sh[...],10m)=0`. Também é possível monitorar o arquivo de log com um item `log[/tmp/5g_monitor_api.log]` em um Zabbix Agent no mesmo servidor.

## Licença

[MIT](../LICENSE)
