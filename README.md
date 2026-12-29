# Miniatura de nuvem na OCI, em Terraform

**Esta infraestrutura nunca foi aplicada.** Não houve conta, `plan` nem `apply` na Oracle Cloud.
Custo, tempo de recuperação e segurança em operação não foram medidos. O que existe é o código e a
verificação dele, sem credencial.

É o desenho de uma aplicação pequena com banco de dados, pensado para caber no Always Free da Oracle.

## O desenho

```
Internet -> [WAF opcional] -> balanceador (HTTPS) -> VM do app (Nginx + app) -> VM do PostgreSQL
                                                          |                          |
                                                          +---- Service Gateway -----+
                                                        (serviços Oracle, sem internet)
```

- As duas VMs ficam em sub-redes privadas, sem IP público. Só o balanceador é público.
- O acesso de administração passa pelo OCI Bastion, e o código recusa liberar o mundo inteiro (`/0`).
- A senha do banco fica num segredo do OCI Vault, criado fora do Terraform.
- O banco agenda um backup lógico diário para um bucket privado, com versionamento e expiração.
- WAF e NAT são opcionais e vêm desligados. Sem certificado, o código só aceita HTTP com uma opção
  explícita de laboratório.

| Arquivo | Conteúdo |
|---|---|
| `network.tf` | rede, sub-redes, rotas e regras de firewall |
| `compute.tf` | as duas VMs e o volume de dados |
| `edge.tf`, `modules/waf` | balanceador, HTTPS e WAF opcional |
| `ops.tf` | backup, permissões, Bastion e logs |
| `templates/` | scripts de inicialização das VMs |
| `tests/` | testes com provedor simulado |

## Conferir sem conta na nuvem

Com Terraform 1.10.5 e TFLint 0.55.1:

```
terraform fmt -check -recursive
terraform init -backend=false -input=false -lockfile=readonly
terraform validate
terraform test
tflint --recursive
```

São os mesmos passos de `.github/workflows/testes.yml`. O `init` baixa o provedor da Oracle; nenhum
passo pede credencial.

## O que os testes provam

Os sete testes usam um provedor simulado. Eles conferem a lógica do código:

- por padrão, só a porta 443 do balanceador aceita entrada de qualquer endereço;
- app e banco não recebem IP público;
- HTTP sem a opção de laboratório, Bastion aberto ao mundo, senha no lugar do segredo e disco acima
  de 200 GB são recusados;
- a sub-rede do Bastion só tem saída SSH para as duas VMs;
- WAF e NAT só aparecem quando ligados.

Eles não provam que a Oracle aceitaria o plano, que as VMs subiriam ou que a aplicação responderia.

## Limites conhecidos

A verificação de firewall confere as regras declaradas e conta as declarações no texto dos arquivos.
Ela não interpreta o plano inteiro.

O Checkov 3.4.14 rodou à parte, em 29/12/2026, e não faz parte dos testes daqui: 9 verificações
passaram e 8 falharam. As falhas continuam abertas:

| Verificação | O que aponta | Situação |
|---|---|---|
| CKV_OCI_2 | volume de dados sem backup de volume | há só o backup lógico do banco, que não o substitui |
| CKV_OCI_3 e CKV_OCI_9 | volume e bucket sem chave própria | o código não configura chave gerida pelo cliente |
| CKV_OCI_4 | criptografia em trânsito do disco de boot | declarada em outro ponto do recurso; não validada na OCI |
| CKV_OCI_16 e CKV_OCI_19, em duas listas | listas de segurança sem regra de entrada | é de propósito: a entrada nas VMs e no balanceador é controlada pelos grupos de segurança |

Outros limites:

- Não há alta disponibilidade: balanceador, VM do app, banco, volume e domínio de disponibilidade são
  únicos.
- O trecho entre o balanceador e a VM do app usa HTTP dentro da rede privada.
- A conexão do app com o banco exige TLS, mas não valida o certificado do servidor.
- O bucket imutável opcional não recebe cópias sozinho, e a regra de retenção dele não é travada.
- Certificado, segredo e grupo de operadores precisam existir antes.
- A Oracle pode recolher instâncias gratuitas ociosas, e contas só gratuitas têm limite de duas redes.

## Estimativa de custo

Valores em dólar, para 744 horas, sem imposto. São contas sobre a tabela pública da Oracle consultada
em 03/12/2026, não uma cotação.

| Item | Dentro da franquia | Sem nenhuma franquia |
|---|---|---|
| VM do banco, A1 com 1 OCPU e 6 GB | 0 | 14,14 |
| 150 GB de disco | 0 | 6,38 |
| Balanceador de 10 Mbps | 0 | 9,15 |

A VM do app usa um tipo que só existe na franquia (E2.1.Micro). Ficam fora da conta o armazenamento de
backup, os logs, o tráfego, o WAF e o NAT. Para o NAT, não encontrei preço publicado.

Fontes: [recursos Always Free](https://docs.oracle.com/en-us/iaas/Content/FreeTier/freetier_topic-Always_Free_Resources.htm),
[API pública de preços](https://apexapps.oracle.com/pls/apex/cetools/api/v1/products/?currencyCode=USD)
e [regras de retenção de buckets](https://docs.oracle.com/en-us/iaas/Content/Object/Tasks/usingretentionrules.htm).

## Licença

Código em MIT, no arquivo `LICENSE`. O provedor da Oracle e as ferramentas têm licenças próprias.
