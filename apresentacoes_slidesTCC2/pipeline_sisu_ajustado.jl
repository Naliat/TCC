include("configuracoes_e_tipos.jl")
include("dados_e_grafo.jl")
include("poda_e_solver_ip.jl")
include("heuristicas_e_auditoria.jl")
include("relatorios_e_exportacao.jl")

function mapear_cursos_para_clusters(blocos::Vector{Vector{Int}}, id_para_curso::Dict{Int, Int64})
    clus_map = Dict{Int64,Int}()
    for (idx, bloco) in enumerate(blocos)
        for v in bloco
            clus_map[id_para_curso[v]] = idx
        end
    end
    return clus_map
end

function resolver_todos_clusters_ip(df_vagas_agrupado::DataFrame, df_cand::DataFrame,
                                    linhas::Vector{LinhaEleg}, clus_map::Dict{Int64,Int},
                                    ranks::Dict{Tuple{ChaveHosp,Int128},Int64},
                                    fronteira::Set{Int128}, opcao_min_glob::Dict{Int128,Int8},
                                    mem_snapshots::Vector{Float64})
    println("\n[*] Resolvendo Programação Inteira ($(uppercase(string(SOLVER_PADRAO))))...")
    matching_ip = Dict{Int128, Union{ChaveHosp,Nothing}}(
        cid => nothing for cid in df_cand.ID_CANDIDATO
    )
    ocupacao_ip = Dict{ChaveHosp, Vector{Int128}}()

    linhas_por_cluster = Dict{Int, Vector{LinhaEleg}}()
    for l in linhas
        cl = get(clus_map, l.id_curso, -1)
        push!(get!(linhas_por_cluster, cl, LinhaEleg[]), l)
    end

    gv = groupby(df_vagas_agrupado, :CLUSTER_ID)
    chaves_validas = [k for k in keys(gv) if k.CLUSTER_ID >= 0]
    df_c_vazio = DataFrame()

    logs_solver = []
    estatisticas_solver = nothing

    @showprogress "Processando $K_TOTAL Clusters (IP): " for chave in chaves_validas
        k = chave.CLUSTER_ID
        df_v_sub = DataFrame(gv[chave])
        linhas_k = get(linhas_por_cluster, k, LinhaEleg[])

        isempty(df_v_sub) && continue

        if k == chaves_validas[1].CLUSTER_ID
            println("\n   [!] Extraindo amostragem rigorosa (@benchmark) para validação do TCC...")
            estatisticas_solver = @benchmark ip_local($df_v_sub, $df_c_vazio, $linhas_k, $ranks, $fronteira, $opcao_min_glob; cluster_id=$k) samples=3 evals=1 seconds=3.0
        end

        df_res, st_solver, tm_solver, estendeu, p_ini, p_fim, passes_p, tm_poda, nnz_c =
            ip_local(df_v_sub, df_c_vazio, linhas_k, ranks, fronteira, opcao_min_glob; cluster_id=k)
        push!(logs_solver, (cluster=k, status=st_solver, tempo=tm_solver, estendido=estendeu,
                            pares_ini=p_ini, pares_fim=p_fim, passes=passes_p, tempo_poda=tm_poda, nnz=nnz_c))

        for row in eachrow(df_res)
            hosp = (row.ID_CURSO, row.MOD_INT)
            matching_ip[row.ID_CANDIDATO] = hosp
            push!(get!(ocupacao_ip, hosp, Int128[]), row.ID_CANDIDATO)
        end
        push!(mem_snapshots, get_current_ram_mb())
    end
    n_aloc_ip = count(!isnothing, values(matching_ip))
    empty!(linhas_por_cluster)
    empty!(opcao_min_glob)
    GC.gc()
    return matching_ip, ocupacao_ip, n_aloc_ip, logs_solver, estatisticas_solver
end

function agrupar_linhas_por_candidato!(linhas::Vector{LinhaEleg}, total_candidatos::Int, capacidade::Dict{ChaveHosp,Int})
    linhas_por_cid = Dict{Int128, Vector{LinhaEleg}}()
    sizehint!(linhas_por_cid, total_candidatos)
    contagens = Dict{ChaveHosp, Int}()
    sizehint!(contagens, length(capacidade))

    for l in linhas
        push!(get!(linhas_por_cid, l.id_candidato, LinhaEleg[]), l)
        hosp = (l.id_curso, l.mod_hospital)
        contagens[hosp] = get(contagens, hosp, 0) + 1
    end
    empty!(linhas)
    GC.gc()

    for (_, l_vec) in linhas_por_cid
        sort!(l_vec, by = l -> (
            l.opcao,
            l.mod_hospital == AC_INT ? Int8(0) : Int8(1),
            l.prio_remanejamento
        ))
    end
    return linhas_por_cid, contagens
end

function executar_heuristicas_globais!(linhas_por_cid::Dict{Int128, Vector{LinhaEleg}},
                                       contagens::Dict{ChaveHosp, Int},
                                       matching_ip::Dict{Int128, Union{ChaveHosp,Nothing}},
                                       ocupacao_ip::Dict{ChaveHosp, Vector{Int128}},
                                       capacidade::Dict{ChaveHosp,Int},
                                       ranks::Dict{Tuple{ChaveHosp,Int128},Int64},
                                       mem_snapshots::Vector{Float64})
    fallback_sisu = build_fallback_sisu(linhas_por_cid)
    m_sisu, o_sisu, fila_sisu, t_sisu = init_gs(fallback_sisu, matching_ip, ocupacao_ip; modo_maxhrt=false)
    @time gale_shapley_incremental!(m_sisu, fila_sisu, fallback_sisu, t_sisu, capacidade, o_sisu, ranks)
    eliminar_pares_bloqueantes!(m_sisu, o_sisu, linhas_por_cid, fallback_sisu, t_sisu, capacidade, ranks; modo_maxhrt=false)
    n_aloc_sisu = count(!isnothing, values(m_sisu))
    pb_sisu = verificar_estabilidade_sisu(m_sisu, o_sisu, linhas_por_cid, capacidade, ranks)

    deficits = Dict{ChaveHosp, Int}()
    sizehint!(deficits, length(capacidade))
    for (hosp, cap) in capacidade
        deficits[hosp] = cap - length(get(o_sisu, hosp, Int128[]))
    end

    empty!(fallback_sisu); empty!(m_sisu); empty!(o_sisu); empty!(fila_sisu); empty!(t_sisu)
    GC.gc()

    razao_por_vaga = Dict{ChaveHosp, Float64}()
    sizehint!(razao_por_vaga, length(capacidade))
    for (hosp, cap) in capacidade
        razao_por_vaga[hosp] = cap > 0 ? get(contagens, hosp, 0) / cap : Inf
    end
    empty!(contagens)

    fallback_lcf = build_fallback_lcf(linhas_por_cid, razao_por_vaga)
    empty!(razao_por_vaga)
    m_lcf, o_lcf, fila_lcf, t_lcf = init_gs(fallback_lcf, matching_ip, ocupacao_ip; modo_maxhrt=true)
    @time gale_shapley_incremental!(m_lcf, fila_lcf, fallback_lcf, t_lcf, capacidade, o_lcf, ranks)
    eliminar_pares_bloqueantes!(m_lcf, o_lcf, linhas_por_cid, fallback_lcf, t_lcf, capacidade, ranks; modo_maxhrt=true)
    n_aloc_lcf = count(!isnothing, values(m_lcf))
    pb_lcf = verificar_estabilidade_maxhrt(m_lcf, o_lcf, linhas_por_cid, capacidade, ranks)

    empty!(fallback_lcf); empty!(m_lcf); empty!(o_lcf); empty!(fila_lcf); empty!(t_lcf)
    GC.gc()

    fallback_odf = build_fallback_odf(linhas_por_cid, deficits)
    empty!(deficits)
    m_odf, o_odf, fila_odf, t_odf = init_gs(fallback_odf, matching_ip, ocupacao_ip; modo_maxhrt=true)
    empty!(matching_ip); empty!(ocupacao_ip)
    GC.gc()

    @time gale_shapley_incremental!(m_odf, fila_odf, fallback_odf, t_odf, capacidade, o_odf, ranks)
    eliminar_pares_bloqueantes!(m_odf, o_odf, linhas_por_cid, fallback_odf, t_odf, capacidade, ranks; modo_maxhrt=true)
    n_aloc_odf = count(!isnothing, values(m_odf))
    push!(mem_snapshots, get_current_ram_mb())

    println("\n[*] Auditando restrições de integridade e estabilidade matemática...")
    pb_odf = verificar_estabilidade_maxhrt(m_odf, o_odf, linhas_por_cid, capacidade, ranks)

    empty!(fallback_odf); empty!(fila_odf); empty!(t_odf); empty!(ranks)
    GC.gc()

    return m_odf, o_odf, n_aloc_sisu, n_aloc_lcf, n_aloc_odf, pb_sisu, pb_lcf, pb_odf
end

function exibir_resumo_comparativo(total_vagas::Int, n_aloc_ip::Int, n_aloc_sisu::Int,
                                   n_aloc_lcf::Int, n_aloc_odf::Int,
                                   pb_sisu::Int, pb_lcf::Int, pb_odf::Int, falhas_multiplas::Int)
    println("----------------------------------------------------------------------")
    println("COMPARATIVO DE CANDIDATOS ALOCADOS (Total de Vagas: $total_vagas):")
    println("  • Fase 1 — Solver IP Local (90 Clusters METIS) : $n_aloc_ip ($(round((n_aloc_ip/total_vagas)*100, digits=2))%)")
    println("  • SiSU Padrão (Gale-Shapley Estrito)           : $n_aloc_sisu ($(round((n_aloc_sisu/total_vagas)*100, digits=2))%)")
    println("  • Heurística LCF (MAX-HRT Incremental)         : $n_aloc_lcf ($(round((n_aloc_lcf/total_vagas)*100, digits=2))%) [+$((n_aloc_lcf - n_aloc_ip)) pós-IP | $(n_aloc_lcf - n_aloc_sisu >= 0 ? "+" : "")$(n_aloc_lcf - n_aloc_sisu) vs SiSU]")
    println("  • Heurística ODF (MAX-HRT Incremental)         : $n_aloc_odf ($(round((n_aloc_odf/total_vagas)*100, digits=2))%) [+$((n_aloc_odf - n_aloc_ip)) pós-IP | $(n_aloc_odf - n_aloc_sisu >= 0 ? "+" : "")$(n_aloc_odf - n_aloc_sisu) vs SiSU]")
    println("----------------------------------------------------------------------")
    println("Pares Bloqueantes (SiSU Padrão - Estrito): $pb_sisu")
    println("Pares Bloqueantes (LCF - MAX-HRT): $pb_lcf")
    println("Pares Bloqueantes (ODF - MAX-HRT): $pb_odf")

    if falhas_multiplas == 0
        println("APROVADA: 100% dos candidatos alocados respeitam a unicidade de vaga.")
    else
        println("FALHA: $falhas_multiplas ocorrências de alocações múltiplas identificadas.")
    end
end

function exportar_todos_resultados_finais!(df_vagas_completo::DataFrame, df_cand::DataFrame,
                                           capacidade::Dict{ChaveHosp,Int},
                                           m_odf::Dict{Int128, Union{ChaveHosp,Nothing}},
                                           o_odf::Dict{ChaveHosp, Vector{Int128}},
                                           linhas_por_cid::Dict{Int128, Vector{LinhaEleg}},
                                           clus_map::Dict{Int64,Int}, fronteira::Set{Int128},
                                           logs_solver, mem_snapshots::Vector{Float64},
                                           estatisticas_solver, total_time::Float64,
                                           total_candidatos::Int, total_vagas::Int,
                                           n_aloc_ip::Int, n_aloc_sisu::Int, n_aloc_lcf::Int, n_aloc_odf::Int,
                                           pb_odf::Int, falhas_multiplas::Int)
    pasta_resultados = USAR_PODA ? "resultados_com_poda" : "resultados_sem_poda"
    mkpath(pasta_resultados)
    println("\nExportando todos os relatórios e gráficos na pasta: $pasta_resultados/ ...")

    exportar_relatorio_solver_txt(logs_solver, joinpath(pasta_resultados, "relatorio_solver_clusters.txt"))
    exportar_relatorio_vagas_csv(df_vagas_completo, capacidade, o_odf, joinpath(pasta_resultados, "ocupacao_vagas_detalhado.csv"))
    exportar_relatorio_memoria(mem_snapshots, estatisticas_solver, joinpath(pasta_resultados, "relatorio_memoria.txt"))
    exportar_relatorio_final_oficial(total_time, total_candidatos, total_vagas, n_aloc_odf, pb_odf, falhas_multiplas,
                                     joinpath(pasta_resultados, "relatorio_oficial_maxhrt.txt");
                                     n_aloc_ip=n_aloc_ip, n_aloc_sisu=n_aloc_sisu, n_aloc_lcf=n_aloc_lcf, n_aloc_odf=n_aloc_odf,
                                     logs_solver=logs_solver)
    nome_csv_final = USAR_PODA ? "resultado_final_com_pre_processamento.csv" : "resultado_final_sem_pre_processamento.csv"
    arq_res_raiz   = joinpath("resultado_final", nome_csv_final)
    arq_res_pasta  = joinpath(pasta_resultados, nome_csv_final)
    exportar_resultado_final_candidatos_csv(df_vagas_completo, m_odf, o_odf, linhas_por_cid, capacidade, arq_res_raiz)
    cp(arq_res_raiz, arq_res_pasta, force=true)

    auditar_remanejamento_cotas(m_odf, linhas_por_cid, joinpath(pasta_resultados, "relatorio_remanejamento_cotas.txt"))
    empty!(linhas_por_cid)
    GC.gc()
    exportar_artefatos_clusters(df_vagas_completo, df_cand, capacidade, o_odf, clus_map, fronteira, logs_solver;
                                arq_cursos=joinpath(pasta_resultados, "clusters_cursos.csv"),
                                arq_sizes=joinpath(pasta_resultados, "cluster_sizes.csv"))
    exportar_relatorios_ociosidade(df_vagas_completo, capacidade, o_odf;
                                   arquivo_tab5=joinpath(pasta_resultados, "tabela5_top10_ociosidade_nacional.txt"),
                                   arquivo_tab6=joinpath(pasta_resultados, "tabela6_top5_ociosidade_regional.txt"),
                                   arquivo_tab7=joinpath(pasta_resultados, "tabela7_ociosidade_modalidades.txt"),
                                   arquivo_png=joinpath(pasta_resultados, "grafico_ociosidade_cotas.png"),
                                   arquivo_json=joinpath(pasta_resultados, "dados_ociosidade.json"),
                                   n_aloc_ip=n_aloc_ip, n_aloc_sisu=n_aloc_sisu, n_aloc_lcf=n_aloc_lcf, n_aloc_odf=n_aloc_odf)

    if isfile("src/gerar_grafico_matplotlib.py")
        try
            run(`python3 src/gerar_grafico_matplotlib.py $pasta_resultados`)
        catch e
            println("Aviso: falha ao gerar grafico com matplotlib: $e")
        end
    end

    println("\n✅ Todos os arquivos e relatórios foram salvos com sucesso na pasta $pasta_resultados/!")
end

function main()
    start_time_global = time()
    println("\n[$(now())] INICIANDO PIPELINE SISU MAX-HRT HÍBRIDO")
    mem_snapshots = Float64[get_current_ram_mb()]

    println("\n[*] Lendo CSVs e mapeando capacidades:")
    @time df_vagas_agrupado, df_cand, capacidade, df_vagas_completo = carregar_dados()
    total_vagas = sum(values(capacidade))
    total_candidatos = length(unique(df_cand.ID_CANDIDATO))
    push!(mem_snapshots, get_current_ram_mb())

    println("\n[*] Construindo grafo de co-inscrições:")
    @time grafo, id_para_curso, _, pesos = construir_grafo_cursos(df_cand)
    push!(mem_snapshots, get_current_ram_mb())

    println("\n[*] Particionando grafo em $K_TOTAL clusters via METIS (multilevel k-way):")
    @time blocos = decompor_grafo_metis(grafo, pesos, K_TOTAL)
    println("      Clusters gerados: $(length(blocos))")
    push!(mem_snapshots, get_current_ram_mb())

    clus_map = mapear_cursos_para_clusters(blocos, id_para_curso)
    df_vagas_agrupado.CLUSTER_ID = [get(clus_map, c, -1) for c in df_vagas_agrupado.ID_CURSO]

    println("\n[*] Pré-processamento e Ranqueamento:")
    @time linhas = expandir_elegibilidade(df_cand, capacidade)
    @time ranks  = calcular_ranks(linhas)
    if USAR_PODA
        @time exportar_gephi_pettersson(df_vagas_completo, linhas, capacidade, ranks; pasta_gephi="AnaliseGephi")
    end
    fronteira = identificar_fronteira(df_cand, clus_map)
    opcao_min_glob = opcao_minima_global(df_cand)
    select!(df_cand, [:ID_CANDIDATO, :ID_CURSO])
    GC.gc()
    push!(mem_snapshots, get_current_ram_mb())

    matching_ip, ocupacao_ip, n_aloc_ip, logs_solver, estatisticas_solver =
        resolver_todos_clusters_ip(df_vagas_agrupado, df_cand, linhas, clus_map, ranks, fronteira, opcao_min_glob, mem_snapshots)

    println("\n[*] Agrupando histórico e executando Heurísticas Gale-Shapley...")
    linhas_por_cid, contagens = agrupar_linhas_por_candidato!(linhas, total_candidatos, capacidade)

    m_odf, o_odf, n_aloc_sisu, n_aloc_lcf, n_aloc_odf, pb_sisu, pb_lcf, pb_odf =
        executar_heuristicas_globais!(linhas_por_cid, contagens, matching_ip, ocupacao_ip, capacidade, ranks, mem_snapshots)

    _, falhas_multiplas = auditar_alocacao_unica(m_odf, o_odf)
    exibir_resumo_comparativo(total_vagas, n_aloc_ip, n_aloc_sisu, n_aloc_lcf, n_aloc_odf, pb_sisu, pb_lcf, pb_odf, falhas_multiplas)

    total_time = time() - start_time_global
    exportar_todos_resultados_finais!(
        df_vagas_completo, df_cand, capacidade, m_odf, o_odf, linhas_por_cid,
        clus_map, fronteira, logs_solver, mem_snapshots, estatisticas_solver,
        total_time, total_candidatos, total_vagas,
        n_aloc_ip, n_aloc_sisu, n_aloc_lcf, n_aloc_odf, pb_odf, falhas_multiplas
    )
    println("\nPIPELINE ENCERRADO!")
end

function cluster_excede_ram_sem_poda(df_v_sub::DataFrame, linhas_k::Vector{LinhaEleg},
                                     fronteira::Set{Int128}, opcao_min_glob::Dict{Int128,Int8})
    vagas_cl = Dict{ChaveHosp,Int}((r.ID_CURSO, r.MOD_INT) => r.QT_VAGAS_CONCORRENCIA for r in eachrow(df_v_sub))
    pares_brutos_cl = 0
    cont_h_cl = Dict{ChaveHosp, Int}()
    for l in linhas_k
        h = (l.id_curso, l.mod_hospital)
        haskey(vagas_cl, h) || continue
        (l.mod_hospital != AC_INT && l.mod_inscricao == AC_INT) && continue
        min_op = get(opcao_min_glob, l.id_candidato, Int8(1))
        (l.id_candidato in fronteira && l.opcao > min_op) && continue
        pares_brutos_cl += 1
        cont_h_cl[h] = get(cont_h_cl, h, 0) + 1
    end
    nnz_bruto = 0
    for m_h in values(cont_h_cl)
        nnz_bruto += (m_h * (m_h + 1)) ÷ 2
    end
    return pares_brutos_cl > LIMITE_ARESTAS_RAM || nnz_bruto > LIMITE_NNZ_RAM
end

function salvar_relatorio_impacto_k(resultados_k::Vector{NamedTuple}, arq_txt::String, arq_csv::String)
    df_out = DataFrame(resultados_k)
    CSV.write(arq_csv, df_out)

    open(arq_txt, "w") do io
        println(io, "==============================================================================================================================")
        println(io, " RELATÓRIO DO IMPACTO DO NÚMERO DE CLUSTERS (K) NO NÚMERO DE CANDIDATOS ALOCADOS E DE FRONTEIRA (OBJETIVO ESPECÍFICO 3)")
        println(io, " Base Nacional SISU 2023: 1.073.024 candidatos | 226.349 vagas | 6.402 cursos")
        println(io, "==============================================================================================================================")
        println(io, rpad("K", 6),
                    rpad("Fronteira", 12),
                    rpad("Internos", 12),
                    rpad("Taxa Front.", 13),
                    rpad("Alocados Fase 1 (PI)", 23),
                    rpad("Optimal (Com Poda)", 20),
                    rpad("Skip RAM (Sem Poda)", 21),
                    rpad("Tempo METIS", 13),
                    "Tempo Solver PI")
        println(io, "-"^126)
        for r in resultados_k
            aloc_str = "$(r.ALOCADOS_FASE1_PI) ($(r.OCUPACAO_FASE1_PCT)%)"
            opt_str  = "$(r.CLUSTERS_OPT_COM_PODA)/$(r.K_EFETIVO)"
            skip_str = "$(r.CLUSTERS_SKIP_SEM_PODA)/$(r.K_EFETIVO)"
            println(io,
                rpad(r.K, 6),
                rpad(r.CANDIDATOS_FRONTEIRA, 12),
                rpad(r.CANDIDATOS_INTERNOS, 12),
                rpad("$(r.TAXA_FRONTEIRA_PCT)%", 13),
                rpad(aloc_str, 23),
                rpad(opt_str, 20),
                rpad(skip_str, 21),
                rpad("$(r.TEMPO_METIS_S)s", 13),
                "$(r.TEMPO_SOLVER_S)s"
            )
        end
        println(io, "==============================================================================================================================")
    end
end

function avaliar_impacto_k(; ks::Vector{Int} = [2, 3, 4, 5, 10, 20, 50, 70, 90, 100, 200, 500, 1000])
    println("\n[$(now())] INICIANDO AVALIAÇÃO DO IMPACTO DE K (OBJETIVO ESPECÍFICO 3)")
    df_vagas_agrupado, df_cand, capacidade, _ = carregar_dados()
    total_vagas = sum(values(capacidade))
    total_candidatos = length(unique(df_cand.ID_CANDIDATO))

    grafo, id_para_curso, _, pesos = construir_grafo_cursos(df_cand)
    linhas = expandir_elegibilidade(df_cand, capacidade)
    ranks  = calcular_ranks(linhas)
    opcao_min_glob = opcao_minima_global(df_cand)
    df_c_vazio = DataFrame()

    mkpath("resultados_com_poda")
    arq_txt = "resultados_com_poda/relatorio_impacto_k_alocados.txt"
    arq_csv = "resultados_com_poda/impacto_k_alocados.csv"

    resultados_k = NamedTuple[]

    for k_val in ks
        t0_m = time()
        blocos = decompor_grafo_metis(grafo, pesos, k_val)
        t_metis = time() - t0_m
        k_efetivo = length(blocos)

        clus_map = mapear_cursos_para_clusters(blocos, id_para_curso)
        fronteira = identificar_fronteira(df_cand, clus_map)
        n_front = length(fronteira)
        n_int   = total_candidatos - n_front
        tx_front = round((n_front / total_candidatos) * 100.0, digits=2)

        df_vagas_agrupado.CLUSTER_ID = [get(clus_map, c, -1) for c in df_vagas_agrupado.ID_CURSO]
        gv = groupby(df_vagas_agrupado, :CLUSTER_ID)
        chaves_validas = [ch for ch in keys(gv) if ch.CLUSTER_ID >= 0]

        linhas_por_cluster = Dict{Int, Vector{LinhaEleg}}()
        for l in linhas
            cl = get(clus_map, l.id_curso, -1)
            push!(get!(linhas_por_cluster, cl, LinhaEleg[]), l)
        end

        n_aloc_ip_k = 0
        n_opt_poda  = 0
        n_skip_sem_poda = 0
        t_poda_k    = 0.0
        t_solver_k  = 0.0

        for chave in chaves_validas
            cid_cl = chave.CLUSTER_ID
            df_v_sub = DataFrame(gv[chave])
            linhas_k = get(linhas_por_cluster, cid_cl, LinhaEleg[])
            isempty(df_v_sub) && continue

            if cluster_excede_ram_sem_poda(df_v_sub, linhas_k, fronteira, opcao_min_glob)
                n_skip_sem_poda += 1
            end

            df_res, st_s, tm_s, _, _, _, _, tm_p, _ = ip_local(
                df_v_sub, df_c_vazio, linhas_k, ranks, fronteira, opcao_min_glob;
                cluster_id=cid_cl, usar_poda=true
            )
            n_aloc_ip_k += nrow(df_res)
            if st_s == "OPTIMAL"
                n_opt_poda += 1
            end
            t_poda_k   += tm_p
            t_solver_k += tm_s
        end

        pct_ip = round((n_aloc_ip_k / total_vagas) * 100.0, digits=2)
        println("  K = $(lpad(k_val, 4)) | Fronteira: $(lpad(n_front, 7)) ($(lpad(tx_front, 5))%) | Internos: $(lpad(n_int, 7)) | Alocados Fase 1 (PI): $(lpad(n_aloc_ip_k, 6)) ($pct_ip%) | Sem Poda RAM Skip: $n_skip_sem_poda/$k_efetivo | Solver: $(round(t_solver_k, digits=2))s")

        push!(resultados_k, (
            K = k_val,
            K_EFETIVO = k_efetivo,
            CANDIDATOS_FRONTEIRA = n_front,
            CANDIDATOS_INTERNOS = n_int,
            TAXA_FRONTEIRA_PCT = tx_front,
            ALOCADOS_FASE1_PI = n_aloc_ip_k,
            OCUPACAO_FASE1_PCT = pct_ip,
            CLUSTERS_OPT_COM_PODA = n_opt_poda,
            CLUSTERS_SKIP_SEM_PODA = n_skip_sem_poda,
            TEMPO_METIS_S = round(t_metis, digits=2),
            TEMPO_PODA_S = round(t_poda_k, digits=2),
            TEMPO_SOLVER_S = round(t_solver_k, digits=2)
        ))
        GC.gc()
    end

    salvar_relatorio_impacto_k(resultados_k, arq_txt, arq_csv)
    println("\n✅ Relatório de impacto de K salvo em: $arq_txt e $arq_csv")
end

if abspath(PROGRAM_FILE) == @__FILE__
    if length(ARGS) > 0 && lowercase(ARGS[1]) == "impacto_k"
        avaliar_impacto_k()
    else
        main()
    end
end
