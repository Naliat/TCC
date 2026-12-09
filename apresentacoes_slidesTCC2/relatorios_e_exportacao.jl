function exportar_relatorio_memoria(snapshots::Vector{Float64}, estatisticas_solver, arquivo::String)
    min_mem = minimum(snapshots)
    max_mem = maximum(snapshots)
    avg_mem = sum(snapshots) / length(snapshots)
    pico_os = Sys.maxrss() / (1024^2)

    open(arquivo, "w") do io
        println(io, "======================================================================")
        println(io, "     RELATÓRIO DE COMPLEXIDADE ESPACIAL (RAM) - MAX-HRT")
        println(io, "======================================================================")
        println(io, "[1] MÉTRICAS GLOBAIS DE EXECUÇÃO")
        println(io, "Limite Inferior (Mínimo)            : ", round(min_mem, digits=2), " MB")
        println(io, "Limite Superior (Pico Algorítmico)  : ", round(max_mem, digits=2), " MB")
        println(io, "Consumo Médio Sustentado            : ", round(avg_mem, digits=2), " MB")
        println(io, "Pico Absoluto do Processo (SO)      : ", round(pico_os, digits=2), " MB")
        println(io, "\n[2] COMPROVAÇÃO ESTATÍSTICA DO SOLVER (BenchmarkTools)")
        if estatisticas_solver !== nothing
            mem_alocada = estatisticas_solver.memory / (1024^2)
            println(io, "Alocação Média por Cluster (O(Nk * Ck)) : ", round(mem_alocada, digits=4), " MB")
            println(io, "Desvio Padrão de Tempo                  : ", round(estatisticas_solver.times |> std, digits=0), " ns")
        else
            println(io, "Estatísticas do solver não coletadas nesta execução.")
        end
        println(io, "======================================================================")
    end
end

function escrever_metricas_solver_oficial(io::IO, logs_solver::Vector)
    isempty(logs_solver) && return
    tot_ini    = sum(hasproperty(l, :pares_ini)  ? l.pares_ini  : 0 for l in logs_solver)
    tot_fim    = sum(hasproperty(l, :pares_fim)  ? l.pares_fim  : 0 for l in logs_solver)
    tot_t_poda = sum(hasproperty(l, :tempo_poda) ? l.tempo_poda : 0.0 for l in logs_solver)
    tot_t_solv = sum(l.tempo for l in logs_solver)
    n_opt      = count(l -> l.status == "OPTIMAL", logs_solver)
    n_skip     = count(l -> startswith(string(l.status), "SKIPPED"), logs_solver)
    n_tlim     = count(l -> startswith(string(l.status), "TIME_LIMIT"), logs_solver)
    red_pct    = tot_ini > 0 ? round((1.0 - tot_fim / tot_ini) * 100.0, digits=2) : 0.0
    println(io, "----------------------------------------------------------------------")
    println(io, "MÉTRICAS DO PRÉ-PROCESSAMENTO (FLUXO EM REDE) E SOLVER IP LOCAL:")
    println(io, "  • Pares (Candidato, Vaga) Iniciais nos Clusters : ", tot_ini)
    println(io, "  • Pares (Candidato, Vaga) Após Poda Pettersson  : ", tot_fim, " (-", red_pct, "%)")
    println(io, "  • Tempo Total do Pré-processamento (Fluxo)      : ", round(tot_t_poda, digits=2), " s")
    println(io, "  • Tempo Total do Solver Gurobi nos Clusters     : ", round(tot_t_solv, digits=2), " s")
    println(io, "  • Clusters com Solução Ótima (OPTIMAL)          : ", n_opt, " / ", length(logs_solver))
    if n_skip > 0 || n_tlim > 0
        println(io, "  • Clusters Pulados (Limite RAM/Arestas)         : ", n_skip)
        println(io, "  • Clusters com Timeout (TIME_LIMIT)             : ", n_tlim)
    end
end

function exportar_relatorio_final_oficial(tempo_exec, total_cand, total_vagas, alocados, pb, falhas, arquivo;
                                          n_aloc_ip::Int=0, n_aloc_sisu::Int=0, n_aloc_lcf::Int=0, n_aloc_odf::Int=0,
                                          logs_solver::Vector=Any[])
    open(arquivo, "w") do io
        println(io, "======================================================================")
        println(io, "          RELATÓRIO OFICIAL MAX-HRT HÍBRIDO (SiSU 2023)")
        println(io, "======================================================================")
        println(io, "Tempo de Execução : ", round(tempo_exec, digits=2), " segundos")
        println(io, "Modo de Execução  : ", USAR_PODA ? "COM PRÉ-PROCESSAMENTO POR FLUXO EM REDE (Pettersson et al., 2021)" : "SEM PRÉ-PROCESSAMENTO (Instância Bruta nos Clusters)")
        println(io, "Total Candidatos  : ", total_cand)
        println(io, "Total de Vagas    : ", total_vagas)
        println(io, "Total Alocados    : ", alocados, " (", round((alocados/total_vagas)*100, digits=2), "% das vagas)")
        println(io, "Vagas Ociosas     : ", total_vagas - alocados)
        println(io, "Pares Bloqueantes : ", pb)
        escrever_metricas_solver_oficial(io, logs_solver)
        println(io, "----------------------------------------------------------------------")
        println(io, "COMPARATIVO DE ALOCAÇÃO ENTRE AS FASES E HEURÍSTICAS:")
        println(io, "  • Fase 1 — Solver IP Local (90 Clusters METIS) : ", n_aloc_ip, " (", round((n_aloc_ip/total_vagas)*100, digits=2), "%)")
        println(io, "  • SiSU Padrão (Gale-Shapley Estrito)           : ", n_aloc_sisu, " (", round((n_aloc_sisu/total_vagas)*100, digits=2), "%)")
        println(io, "  • Heurística LCF (MAX-HRT Incremental)         : ", n_aloc_lcf, " (", round((n_aloc_lcf/total_vagas)*100, digits=2), "%) [+", n_aloc_lcf - n_aloc_ip, " pós-IP | ", (n_aloc_lcf - n_aloc_sisu >= 0 ? "+" : ""), n_aloc_lcf - n_aloc_sisu, " vs SiSU]")
        println(io, "  • Heurística ODF (MAX-HRT Incremental)         : ", n_aloc_odf, " (", round((n_aloc_odf/total_vagas)*100, digits=2), "%) [+", n_aloc_odf - n_aloc_ip, " pós-IP | ", (n_aloc_odf - n_aloc_sisu >= 0 ? "+" : ""), n_aloc_odf - n_aloc_sisu, " vs SiSU]")
        println(io, "----------------------------------------------------------------------")
        estendidos = [l for l in logs_solver if hasproperty(l, :estendido) && l.estendido]
        if !isempty(estendidos)
            println(io, "CLUSTERS QUE EXCEDERAM O LIMITE INICIAL DE 300s (MODO ESTENDIDO ATÉ 24h):")
            for c in estendidos
                println(io, "  • Cluster #", c.cluster, ": status ", c.status, " em ", round(c.tempo, digits=2), " s (", round(c.tempo / 60, digits=2), " min)")
            end
            println(io, "----------------------------------------------------------------------")
        end
        println(io, "Status: ", pb == 0 && falhas == 0 ? "SUCESSO! MATCHING FRACAMENTE ESTÁVEL E MAXIMIZADO." : "ATENÇÃO: INCONSISTÊNCIAS DETECTADAS nas restrições matemáticas.")
        println(io, "======================================================================")
    end
end

function auditar_remanejamento_cotas(matching, linhas_por_cid, arquivo)
    remanejamentos = Dict{Tuple{String, String}, Int}()
    total_remapeados = 0

    for (cid, hosp_atual) in matching
        hosp_atual === nothing && continue
        linhas = get(linhas_por_cid, cid, LinhaEleg[])

        idx = findfirst(l -> (l.id_curso, l.mod_hospital) == hosp_atual, linhas)
        if idx !== nothing
            linha = linhas[idx]
            if linha.mod_inscricao != linha.mod_hospital
                mod_orig = get(INT_TO_MOD, linha.mod_inscricao, "N/A")
                mod_dest = get(INT_TO_MOD, linha.mod_hospital, "N/A")
                chave = (mod_orig, mod_dest)
                remanejamentos[chave] = get(remanejamentos, chave, 0) + 1
                total_remapeados += 1
            end
        end
    end

    open(arquivo, "w") do io
        println(io, "==================================================")
        println(io, " RELATÓRIO DE REMANEJAMENTO DE COTAS (MAX-HRT)")
        println(io, "==================================================")
        println(io, "Total de Candidatos Remanejados: ", total_remapeados)
        println(io, "--------------------------------------------------")
        println(io, "DETALHAMENTO POR COTA (ORIGEM -> DESTINO):")

        pares_ordenados = sort(collect(remanejamentos), by=x->x[2], rev=true)
        for ((origem, destino), qtd) in pares_ordenados
            println(io, rpad(origem, 12), " -> ", rpad(destino, 12), " : ", qtd, " candidato(s)")
        end
        println(io, "==================================================")
    end
end

function extrair_metadados_cursos_modalidades(df_vagas::DataFrame)
    dict_meta = Dict{Tuple{Int64, String}, NamedTuple{(:no_curso, :sg_ies, :no_campus, :sg_uf, :turno, :vagas_mod), Tuple{String, String, String, String, String, Int}}}()
    for r in eachrow(df_vagas)
        cid_curso = r.ID_CURSO
        mod_str   = string(r.MODALIDADE)
        no_c      = hasproperty(r, :NO_CURSO) ? string(r.NO_CURSO) : "N/A"
        ies       = hasproperty(r, :SG_IES) ? string(r.SG_IES) : "N/A"
        camp      = hasproperty(r, :NO_CAMPUS) ? string(r.NO_CAMPUS) : "N/A"
        uf        = hasproperty(r, :SG_UF_CAMPUS) ? string(r.SG_UF_CAMPUS) : "N/A"
        tur       = hasproperty(r, :DS_TURNO) ? string(r.DS_TURNO) : "N/A"
        vag       = hasproperty(r, :QT_VAGAS_CONCORRENCIA) ? Int(r.QT_VAGAS_CONCORRENCIA) : 0
        dict_meta[(cid_curso, mod_str)] = (no_curso=no_c, sg_ies=ies, no_campus=camp, sg_uf=uf, turno=tur, vagas_mod=vag)
    end
    return dict_meta
end

function calcular_posicao_candidatos_alocados(ocupacao::Dict{ChaveHosp, Vector{Int128}},
                                              linhas_por_cid::Dict{Int128, Vector{LinhaEleg}},
                                              n_alocados::Int)
    posicao_no_curso = Dict{Tuple{ChaveHosp, Int128}, Int}()
    sizehint!(posicao_no_curso, n_alocados)

    for (hosp, cids) in ocupacao
        isempty(cids) && continue
        linhas_hosp = Vector{Tuple{LinhaEleg, Int128}}()
        sizehint!(linhas_hosp, length(cids))
        for cid in cids
            l_vec = get(linhas_por_cid, cid, LinhaEleg[])
            idx = findfirst(l -> (l.id_curso, l.mod_hospital) == hosp, l_vec)
            if idx !== nothing
                push!(linhas_hosp, (l_vec[idx], cid))
            end
        end
        sort!(linhas_hosp, by=x->x[1])
        for (pos, (_, cid)) in enumerate(linhas_hosp)
            posicao_no_curso[(hosp, cid)] = pos
        end
    end
    return posicao_no_curso
end

function exportar_resultado_final_candidatos_csv(
    df_vagas::DataFrame,
    matching::Dict{Int128, Union{ChaveHosp, Nothing}},
    ocupacao::Dict{ChaveHosp, Vector{Int128}},
    linhas_por_cid::Dict{Int128, Vector{LinhaEleg}},
    capacidade::Dict{ChaveHosp, Int},
    arquivo_csv::String
)
    println("\n[*] Exportando resultado final individual de candidatos alocados para: ", arquivo_csv)
    mkpath(dirname(arquivo_csv))

    dict_meta = extrair_metadados_cursos_modalidades(df_vagas)
    n_alocados = count(!isnothing, values(matching))
    posicao_no_curso = calcular_posicao_candidatos_alocados(ocupacao, linhas_por_cid, n_alocados)

    v_id_cand    = Vector{String}(undef, n_alocados)
    v_id_curso   = Vector{Int64}(undef, n_alocados)
    v_no_curso   = Vector{String}(undef, n_alocados)
    v_sg_ies     = Vector{String}(undef, n_alocados)
    v_no_campus  = Vector{String}(undef, n_alocados)
    v_sg_uf      = Vector{String}(undef, n_alocados)
    v_turno      = Vector{String}(undef, n_alocados)
    v_opcao      = Vector{Int8}(undef, n_alocados)
    v_mod_insc   = Vector{String}(undef, n_alocados)
    v_mod_aloc   = Vector{String}(undef, n_alocados)
    v_posicao    = Vector{Int}(undef, n_alocados)
    v_vagas_mod  = Vector{Int}(undef, n_alocados)
    v_nota_final = Vector{Float32}(undef, n_alocados)
    v_status     = fill("APROVADO", n_alocados)

    cands_alocados = Tuple{ChaveHosp, Int128}[]
    sizehint!(cands_alocados, n_alocados)
    for (cid, hosp) in matching
        hosp === nothing && continue
        push!(cands_alocados, (hosp, cid))
    end
    sort!(cands_alocados, by = x -> (x[1][1], x[1][2], get(posicao_no_curso, (x[1], x[2]), 999999)))

    for (i, (hosp, cid)) in enumerate(cands_alocados)
        l_vec = get(linhas_por_cid, cid, LinhaEleg[])
        idx = findfirst(l -> (l.id_curso, l.mod_hospital) == hosp, l_vec)
        linha = idx !== nothing ? l_vec[idx] : nothing

        mod_aloc_str = get(INT_TO_MOD, hosp[2], "N/A")
        mod_insc_str = (linha !== nothing) ? get(INT_TO_MOD, linha.mod_inscricao, mod_aloc_str) : mod_aloc_str
        meta = get(dict_meta, (hosp[1], mod_aloc_str), (no_curso="N/A", sg_ies="N/A", no_campus="N/A", sg_uf="N/A", turno="N/A", vagas_mod=get(capacidade, hosp, 0)))

        v_id_cand[i]    = string(cid)
        v_id_curso[i]   = hosp[1]
        v_no_curso[i]   = meta.no_curso
        v_sg_ies[i]     = meta.sg_ies
        v_no_campus[i]  = meta.no_campus
        v_sg_uf[i]      = meta.sg_uf
        v_turno[i]      = meta.turno
        v_opcao[i]      = (linha !== nothing) ? linha.opcao : Int8(1)
        v_mod_insc[i]   = mod_insc_str
        v_mod_aloc[i]   = mod_aloc_str
        v_posicao[i]    = get(posicao_no_curso, (hosp, cid), 0)
        v_vagas_mod[i]  = meta.vagas_mod > 0 ? meta.vagas_mod : get(capacidade, hosp, 0)
        v_nota_final[i] = (linha !== nothing) ? round(linha.nota_geral, digits=2) : 0.0f0
    end

    df_saida = DataFrame(
        ID_CANDIDATO          = v_id_cand,
        ID_CURSO              = v_id_curso,
        NO_CURSO              = v_no_curso,
        SG_IES                = v_sg_ies,
        NO_CAMPUS             = v_no_campus,
        SG_UF_CAMPUS          = v_sg_uf,
        DS_TURNO              = v_turno,
        OPCAO_ALOCADA         = v_opcao,
        MODALIDADE_INSCRICAO  = v_mod_insc,
        MODALIDADE_ALOCADA    = v_mod_aloc,
        POSICAO_VAGA          = v_posicao,
        QT_VAGAS_MODALIDADE   = v_vagas_mod,
        NOTA_CANDIDATO        = v_nota_final,
        STATUS_ALOCACAO       = v_status
    )

    CSV.write(arquivo_csv, df_saida)
    println("✅ Arquivo de resultado final gerado com sucesso: ", arquivo_csv, " (", nrow(df_saida), " candidatos alocados)")
    return df_saida
end

function exportar_relatorio_vagas_csv(df_vagas::DataFrame, capacidade::Dict{ChaveHosp,Int},
                                      ocupacao::Dict{ChaveHosp, Vector{Int128}}, arquivo::String)
    dict_nomes = Dict{Int64, Tuple{String, String}}()
    for r in eachrow(df_vagas)
        ies   = hasproperty(r, :SG_IES)   ? string(r.SG_IES)   : "N/A"
        curso = hasproperty(r, :NO_CURSO) ? string(r.NO_CURSO) : "N/A"
        dict_nomes[r.ID_CURSO] = (ies, curso)
    end

    n = length(capacidade)
    ids_c = Vector{Int64}(undef, n)
    facs  = Vector{String}(undef, n)
    nomes = Vector{String}(undef, n)
    mods  = Vector{String}(undef, n)
    caps  = Vector{Int}(undef, n)
    aloc  = Vector{Int}(undef, n)
    ocio  = Vector{Int}(undef, n)

    for (i, (hosp, cap)) in enumerate(capacidade)
        curso_id = hosp[1]
        n_aloc   = length(get(ocupacao, hosp, Int128[]))
        ies_nome, curso_nome = get(dict_nomes, curso_id, ("-", "-"))
        ids_c[i] = curso_id
        facs[i]  = ies_nome
        nomes[i] = curso_nome
        mods[i]  = get(INT_TO_MOD, hosp[2], "DESCONHECIDA")
        caps[i]  = cap
        aloc[i]  = n_aloc
        ocio[i]  = cap - n_aloc
    end

    df_out = DataFrame(ID_CURSO=ids_c, FACULDADE=facs, NOME_CURSO=nomes,
                       MODALIDADE=mods, CAPACIDADE_TOTAL=caps,
                       VAGAS_PREENCHIDAS=aloc, VAGAS_OCIOSAS=ocio)
    sort!(df_out, [:ID_CURSO, :MODALIDADE])
    CSV.write(arquivo, df_out)
end

function exportar_relatorio_solver_txt(logs_solver, arquivo::String)
    open(arquivo, "w") do io
        println(io, " RELATÓRIO DE DESEMPENHO DO SOLVER POR CLUSTER (FASE LOCAL - ", USAR_PODA ? "COM PODA POR FLUXO EM REDE (PETTERSSON ET AL., 2021)" : "SEM PODA", ")")
        println(io, rpad("CLUSTER ID", 12), rpad("STATUS", 20), rpad("PARES ANTES", 14), rpad("PARES DEPOIS", 14), rpad("PODA (s)", 11), rpad("SOLVER (s)", 12), "OBSERVAÇÃO")
        println(io, "-"^102)

        tempo_total = 0.0
        tempo_poda_total = 0.0
        pares_ini_total = 0
        pares_fim_total = 0
        clusters_estendidos = []
        for log in logs_solver
            est    = hasproperty(log, :estendido)  && log.estendido
            p_ini  = hasproperty(log, :pares_ini)  ? log.pares_ini  : 0
            p_fim  = hasproperty(log, :pares_fim)  ? log.pares_fim  : 0
            t_pod  = hasproperty(log, :tempo_poda) ? log.tempo_poda : 0.0
            passes = hasproperty(log, :passes)     ? log.passes     : 0
            obs = est ? "[Passou 300s -> Extendido 24h]" : (passes > 0 ? "[$passes passadas fluxo]" : "")
            println(io,
                rpad(log.cluster, 12),
                rpad(log.status, 20),
                rpad(p_ini, 14),
                rpad(p_fim, 14),
                rpad(round(t_pod, digits=4), 11),
                rpad(round(log.tempo, digits=4), 12),
                obs
            )
            tempo_total += log.tempo
            tempo_poda_total += t_pod
            pares_ini_total += p_ini
            pares_fim_total += p_fim
            if est
                push!(clusters_estendidos, (cluster=log.cluster, status=log.status, tempo=log.tempo))
            end
        end
        println(io, "-"^102)
        red_pct = pares_ini_total > 0 ? round((1.0 - pares_fim_total / pares_ini_total) * 100.0, digits=2) : 0.0
        println(io, "PARES TOTAIS NOS CLUSTERS (ANTES -> DEPOIS): ", pares_ini_total, " -> ", pares_fim_total, " (-", red_pct, "%)")
        println(io, "TEMPO TOTAL DO PRÉ-PROCESSAMENTO (FLUXO)   : ", round(tempo_poda_total, digits=4), " s")
        println(io, "TEMPO TOTAL DE PROCESSAMENTO DO SOLVER     : ", round(tempo_total, digits=4), " s")
        if !isempty(clusters_estendidos)
            println(io, "\nCLUSTERS QUE PASSARAM DO LIMITE INICIAL DE 300s E PRECISARAM DE TEMPO ESTENDIDO:")
            for c in clusters_estendidos
                println(io, "  • Cluster #", c.cluster, ": status ", c.status, " em ", round(c.tempo, digits=2), " s (", round(c.tempo / 60, digits=2), " min)")
            end
        end
    end
end

function extrair_metadados_institucionais_cursos(df_vagas::DataFrame)
    meta_cursos = Dict{Int64, Tuple{String, String, String, String}}()
    for r in eachrow(df_vagas)
        cid = Int64(r.ID_CURSO)
        haskey(meta_cursos, cid) && continue
        ies    = hasproperty(r, :SG_IES)    ? string(r.SG_IES)    : "N/A"
        campus = hasproperty(r, :NO_CAMPUS) ? string(r.NO_CAMPUS) : "N/A"
        curso  = hasproperty(r, :NO_CURSO)  ? string(r.NO_CURSO)  : "N/A"
        reg    = inferir_regiao_curso(r)
        meta_cursos[cid] = (ies, campus, curso, reg)
    end
    return meta_cursos
end

function agregar_capacidade_e_ocupacao_por_curso(capacidade::Dict{ChaveHosp,Int},
                                                 ocupacao::Dict{ChaveHosp, Vector{Int128}})
    cap_por_curso  = Dict{Int64, Int}()
    aloc_por_curso = Dict{Int64, Int}()
    for (hosp, cap) in capacidade
        cid = hosp[1]
        n_aloc = length(get(ocupacao, hosp, Int128[]))
        cap_por_curso[cid]  = get(cap_por_curso, cid, 0) + cap
        aloc_por_curso[cid] = get(aloc_por_curso, cid, 0) + n_aloc
    end
    return cap_por_curso, aloc_por_curso
end

function mapear_candidatos_por_curso_e_cluster(df_cand::DataFrame, clus_map::Dict{Int64,Int})
    cands_por_curso   = Dict{Int64, Set{Int128}}()
    cands_por_cluster = Dict{Int, Set{Int128}}()
    ids_c = df_cand.ID_CANDIDATO
    cur_c = df_cand.ID_CURSO

    @inbounds for i in 1:length(ids_c)
        cid_cand = ids_c[i]
        curso_id = cur_c[i]
        push!(get!(cands_por_curso, curso_id, Set{Int128}()), cid_cand)
        cl = get(clus_map, curso_id, -1)
        if cl >= 0
            push!(get!(cands_por_cluster, cl, Set{Int128}()), cid_cand)
        end
    end
    return cands_por_curso, cands_por_cluster
end

function construir_df_clusters_cursos(todos_cursos::Vector{Int64}, meta_cursos, clus_map::Dict{Int64,Int},
                                      cap_por_curso::Dict{Int64, Int}, aloc_por_curso::Dict{Int64, Int},
                                      cands_por_curso::Dict{Int64, Set{Int128}}, fronteira::Set{Int128})
    nc = length(todos_cursos)
    v_id_curso   = Vector{Int64}(undef, nc)
    v_ies        = Vector{String}(undef, nc)
    v_campus     = Vector{String}(undef, nc)
    v_curso      = Vector{String}(undef, nc)
    v_regiao     = Vector{String}(undef, nc)
    v_cluster    = Vector{Int}(undef, nc)
    v_cap        = Vector{Int}(undef, nc)
    v_aloc       = Vector{Int}(undef, nc)
    v_ocio       = Vector{Int}(undef, nc)
    v_tot_cand   = Vector{Int}(undef, nc)
    v_internos   = Vector{Int}(undef, nc)
    v_fronteira  = Vector{Int}(undef, nc)
    v_taxa_front = Vector{Float64}(undef, nc)

    cursos_por_cluster = Dict{Int, Vector{Int64}}()

    for (idx, cid) in enumerate(todos_cursos)
        ies, campus, nome_c, reg = get(meta_cursos, cid, ("N/A", "N/A", "N/A", "Outra"))
        cl = get(clus_map, cid, -1)
        cl >= 0 && push!(get!(cursos_por_cluster, cl, Int64[]), cid)

        cap  = get(cap_por_curso, cid, 0)
        aloc = get(aloc_por_curso, cid, 0)
        ocio = cap - aloc

        conj_c = get(cands_por_curso, cid, Set{Int128}())
        tot_c  = length(conj_c)
        n_fr   = count(c -> c in fronteira, conj_c)
        n_in   = tot_c - n_fr
        tx_fr  = tot_c > 0 ? round((n_fr / tot_c) * 100.0, digits=2) : 0.0

        v_id_curso[idx]   = cid
        v_ies[idx]        = ies
        v_campus[idx]     = campus
        v_curso[idx]      = nome_c
        v_regiao[idx]     = reg
        v_cluster[idx]    = cl
        v_cap[idx]        = cap
        v_aloc[idx]       = aloc
        v_ocio[idx]       = ocio
        v_tot_cand[idx]   = tot_c
        v_internos[idx]   = n_in
        v_fronteira[idx]  = n_fr
        v_taxa_front[idx] = tx_fr
    end

    df_clusters_cursos = DataFrame(
        ID_CURSO             = v_id_curso,
        SG_IES               = v_ies,
        NO_CAMPUS            = v_campus,
        NO_CURSO             = v_curso,
        REGIAO               = v_regiao,
        CLUSTER_ID           = v_cluster,
        CAPACIDADE_VAGAS     = v_cap,
        VAGAS_ALOCADAS       = v_aloc,
        VAGAS_OCIOSAS        = v_ocio,
        TOTAL_CANDIDATOS     = v_tot_cand,
        CANDIDATOS_INTERNOS  = v_internos,
        CANDIDATOS_FRONTEIRA = v_fronteira,
        TAXA_FRONTEIRA_PCT   = v_taxa_front
    )
    sort!(df_clusters_cursos, [:CLUSTER_ID, :ID_CURSO])
    return df_clusters_cursos, cursos_por_cluster
end

function construir_df_cluster_sizes(cursos_por_cluster::Dict{Int, Vector{Int64}},
                                    cands_por_cluster::Dict{Int, Set{Int128}},
                                    cap_por_curso::Dict{Int64, Int},
                                    aloc_por_curso::Dict{Int64, Int},
                                    fronteira::Set{Int128},
                                    logs_solver)
    mapa_solver = Dict{Int, Tuple{String, Float64}}()
    for log in logs_solver
        mapa_solver[log.cluster] = (string(log.status), Float64(log.tempo))
    end

    clusters_ord = sort!(collect(keys(cursos_por_cluster)))
    nk = length(clusters_ord)

    c_id         = Vector{Int}(undef, nk)
    c_num_cursos = Vector{Int}(undef, nk)
    c_tot_cand   = Vector{Int}(undef, nk)
    c_internos   = Vector{Int}(undef, nk)
    c_fronteira  = Vector{Int}(undef, nk)
    c_taxa_front = Vector{Float64}(undef, nk)
    c_cap        = Vector{Int}(undef, nk)
    c_aloc       = Vector{Int}(undef, nk)
    c_ocio       = Vector{Int}(undef, nk)
    c_status     = Vector{String}(undef, nk)
    c_tempo      = Vector{Float64}(undef, nk)

    for (i, cl) in enumerate(clusters_ord)
        lista_c = cursos_por_cluster[cl]
        conj_cl = get(cands_por_cluster, cl, Set{Int128}())
        tot_cl  = length(conj_cl)
        n_fr_cl = count(c -> c in fronteira, conj_cl)
        n_in_cl = tot_cl - n_fr_cl
        tx_fr   = tot_cl > 0 ? round((n_fr_cl / tot_cl) * 100.0, digits=2) : 0.0

        cap_cl  = sum(get(cap_por_curso, c, 0) for c in lista_c; init=0)
        aloc_cl = sum(get(aloc_por_curso, c, 0) for c in lista_c; init=0)
        ocio_cl = cap_cl - aloc_cl

        st_s, tm_s = get(mapa_solver, cl, ("N/A", 0.0))

        c_id[i]         = cl
        c_num_cursos[i] = length(lista_c)
        c_tot_cand[i]   = tot_cl
        c_internos[i]   = n_in_cl
        c_fronteira[i]  = n_fr_cl
        c_taxa_front[i] = tx_fr
        c_cap[i]        = cap_cl
        c_aloc[i]       = aloc_cl
        c_ocio[i]       = ocio_cl
        c_status[i]     = st_s
        c_tempo[i]      = round(tm_s, digits=4)
    end

    df_cluster_sizes = DataFrame(
        CLUSTER_ID           = c_id,
        NUM_CURSOS           = c_num_cursos,
        TOTAL_CANDIDATOS     = c_tot_cand,
        CANDIDATOS_INTERNOS  = c_internos,
        CANDIDATOS_FRONTEIRA = c_fronteira,
        TAXA_FRONTEIRA_PCT   = c_taxa_front,
        CAPACIDADE_VAGAS     = c_cap,
        VAGAS_ALOCADAS       = c_aloc,
        VAGAS_OCIOSAS        = c_ocio,
        STATUS_SOLVER        = c_status,
        TEMPO_SOLVER_S       = c_tempo
    )
    sort!(df_cluster_sizes, :CLUSTER_ID)
    return df_cluster_sizes
end

function exportar_artefatos_clusters(
        df_vagas::DataFrame,
        df_cand::DataFrame,
        capacidade::Dict{ChaveHosp,Int},
        ocupacao::Dict{ChaveHosp, Vector{Int128}},
        clus_map::Dict{Int64,Int},
        fronteira::Set{Int128},
        logs_solver;
        arq_cursos::String="clusters_cursos.csv",
        arq_sizes::String="cluster_sizes.csv")

    meta_cursos = extrair_metadados_institucionais_cursos(df_vagas)
    cap_por_curso, aloc_por_curso = agregar_capacidade_e_ocupacao_por_curso(capacidade, ocupacao)
    cands_por_curso, cands_por_cluster = mapear_candidatos_por_curso_e_cluster(df_cand, clus_map)

    todos_cursos = sort!(collect(union(keys(cap_por_curso), keys(clus_map))))
    df_clusters_cursos, cursos_por_cluster = construir_df_clusters_cursos(
        todos_cursos, meta_cursos, clus_map, cap_por_curso, aloc_por_curso, cands_por_curso, fronteira
    )
    CSV.write(arq_cursos, df_clusters_cursos)

    df_cluster_sizes = construir_df_cluster_sizes(
        cursos_por_cluster, cands_por_cluster, cap_por_curso, aloc_por_curso, fronteira, logs_solver
    )
    CSV.write(arq_sizes, df_cluster_sizes)
end

function indexar_global_pettersson(linhas_ord::Vector{LinhaEleg},
                                   capacidade::Dict{ChaveHosp,Int},
                                   ranks::Dict{Tuple{ChaveHosp,Int128},Int64})
    cands_unicos = unique(l.id_candidato for l in linhas_ord)
    cand_to_idx  = Dict{Int128, Int32}(c => Int32(i) for (i, c) in enumerate(cands_unicos))
    hosps_unicos = collect(keys(capacidade))
    hosp_to_idx  = Dict{ChaveHosp, Int32}(h => Int32(i) for (i, h) in enumerate(hosps_unicos))
    n_cand = length(cands_unicos)
    n_hosp = length(hosps_unicos)
    cap_vec = zeros(Int32, n_hosp)
    for (h, idx_h) in hosp_to_idx
        cap_vec[idx_h] = Int32(get(capacidade, h, 0))
    end

    cand_hosps = [Tuple{Int32, Int8}[] for _ in 1:n_cand]
    hosp_list  = [Tuple{Int64, Int32}[] for _ in 1:n_hosp]
    par_vistos = Set{Tuple{Int32, Int32}}()
    sizehint!(par_vistos, length(linhas_ord))

    for l in linhas_ord
        ic = cand_to_idx[l.id_candidato]
        ih = get(hosp_to_idx, (l.id_curso, l.mod_hospital), Int32(0))
        ih == 0 && continue
        cap_vec[ih] <= 0 && continue
        par = (ic, ih)
        par in par_vistos && continue
        push!(par_vistos, par)
        push!(cand_hosps[ic], (ih, l.opcao))
        r = get(ranks, ((l.id_curso, l.mod_hospital), l.id_candidato), typemax(Int64))
        push!(hosp_list[ih], (r, ic))
    end

    hosp_cands = [Int32[] for _ in 1:n_hosp]
    hosp_ranks = [Int64[] for _ in 1:n_hosp]
    for ih in 1:n_hosp
        lst = hosp_list[ih]
        sort!(lst, by = x -> x[1])
        hosp_cands[ih] = Int32[x[2] for x in lst]
        hosp_ranks[ih] = Int64[x[1] for x in lst]
    end
    empty!(hosp_list)
    return cand_to_idx, hosp_to_idx, n_cand, n_hosp, cap_vec, cand_hosps, par_vistos, hosp_cands, hosp_ranks
end

function tentar_alocacao_direta_global!(ic::Int32, ih::Int32, op_h::Int8,
                                        ch::Vector{Tuple{Int32, Int8}},
                                        hosp_na_rede::BitVector, res_hosp::Vector{Int32},
                                        cap_vec::Vector{Int32}, hosp_ativos::Vector{Int32},
                                        match_cand::Vector{Int32}, matched_cands::Vector{Vector{Int32}})
    @inbounds for (ihp, op_hp) in ch
        ihp == ih && continue
        op_hp > op_h && break
        if !hosp_na_rede[ihp]
            hosp_na_rede[ihp] = true
            res_hosp[ihp] = cap_vec[ihp]
            push!(hosp_ativos, ihp)
        end
        if res_hosp[ihp] > 0
            res_hosp[ihp] -= Int32(1)
            match_cand[ic] = ihp
            push!(matched_cands[ihp], ic)
            return true
        end
    end
    return false
end

function buscar_caminho_aumentante_global!(ic::Int32, ih::Int32, op_h::Int8,
                                           ch::Vector{Tuple{Int32, Int8}},
                                           bfs_token::Int32, bfs_queue::Vector{Int32},
                                           vis_hosp::Vector{Int32}, vis_cand::Vector{Int32},
                                           parent_hosp_c::Vector{Int32}, parent_cand_h::Vector{Int32},
                                           matched_cands::Vector{Vector{Int32}}, cand_hosps::Vector{Vector{Tuple{Int32, Int8}}},
                                           op_h_no_cand::Vector{Int8}, hosp_na_rede::BitVector,
                                           res_hosp::Vector{Int32}, cap_vec::Vector{Int32},
                                           hosp_ativos::Vector{Int32}, match_cand::Vector{Int32})
    empty!(bfs_queue)
    hosp_livre = Int32(0)
    @inbounds for (ihp, op_hp) in ch
        ihp == ih && continue
        op_hp > op_h && break
        if vis_hosp[ihp] != bfs_token
            vis_hosp[ihp] = bfs_token
            parent_hosp_c[ihp] = ic
            push!(bfs_queue, ihp)
        end
    end
    head = 1
    @inbounds while hosp_livre == 0 && head <= length(bfs_queue)
        u_h = bfs_queue[head]; head += 1
        for c_prev in matched_cands[u_h]
            vis_cand[c_prev] == bfs_token && continue
            vis_cand[c_prev] = bfs_token
            parent_cand_h[c_prev] = u_h
            ch_prev = cand_hosps[c_prev]
            op_prev = op_h_no_cand[c_prev]
            for (v_h, op_vh) in ch_prev
                v_h == ih && continue
                op_vh > op_prev && break
                if !hosp_na_rede[v_h]
                    hosp_na_rede[v_h] = true
                    res_hosp[v_h] = cap_vec[v_h]
                    push!(hosp_ativos, v_h)
                end
                if vis_hosp[v_h] != bfs_token
                    vis_hosp[v_h] = bfs_token
                    parent_hosp_c[v_h] = c_prev
                    if res_hosp[v_h] > 0; hosp_livre = v_h; break; end
                    push!(bfs_queue, v_h)
                end
            end
            hosp_livre != 0 && break
        end
    end
    if hosp_livre != 0
        aplicar_caminho_aumentante!(hosp_livre, ic, res_hosp, parent_hosp_c, parent_cand_h, matched_cands, match_cand)
        return true
    end
    return false
end

function executar_poda_global_gephi(linhas::Vector{LinhaEleg},
                                    capacidade::Dict{ChaveHosp,Int},
                                    ranks::Dict{Tuple{ChaveHosp,Int128},Int64})
    linhas_ord = copy(linhas)
    ordenar_linhas_canonicamente!(linhas_ord)

    cand_to_idx, hosp_to_idx, n_cand, n_hosp, cap_vec, cand_hosps, par_vistos, hosp_cands, hosp_ranks =
        indexar_global_pettersson(linhas_ord, capacidade, ranks)

    op_h_no_cand  = zeros(Int8, n_cand)
    match_cand    = zeros(Int32, n_cand)
    res_hosp      = zeros(Int32, n_hosp)
    hosp_na_rede  = falses(n_hosp)
    hosp_ativos   = Int32[]
    matched_cands = [Int32[] for _ in 1:n_hosp]
    vis_hosp      = zeros(Int32, n_hosp)
    vis_cand      = zeros(Int32, n_cand)
    parent_hosp_c = zeros(Int32, n_hosp)
    parent_cand_h = zeros(Int32, n_cand)
    bfs_queue     = Int32[]
    bfs_token     = Int32(0)

    pass = 1
    while pass <= 50
        rem_pass = 0
        for ih in Int32(1):Int32(n_hosp)
            L_c = hosp_cands[ih]
            L_r = hosp_ranks[ih]
            m = length(L_c)
            q_h = cap_vec[ih]
            m <= q_h && continue
            empty!(hosp_ativos)
            F = Int32(0)
            corte_pos = 0
            @inbounds for idx in 1:m
                ic = L_c[idx]
                ch = cand_hosps[ic]
                op_ih = Int8(2)
                for (ihp, op_p) in ch
                    if ihp == ih; op_ih = op_p; break; end
                end
                op_h_no_cand[ic] = op_ih
                match_cand[ic] = Int32(0)
            end
            t = 1
            while t <= m
                r_atual = L_r[t]
                t_end = t
                @inbounds while t_end < m && L_r[t_end + 1] == r_atual; t_end += 1; end
                for pos in t:t_end
                    ic = L_c[pos]
                    ch = cand_hosps[ic]
                    op_h = op_h_no_cand[ic]
                    if tentar_alocacao_direta_global!(ic, ih, op_h, ch, hosp_na_rede, res_hosp, cap_vec, hosp_ativos, match_cand, matched_cands)
                        F += Int32(1)
                        continue
                    end
                    bfs_token += Int32(1)
                    if buscar_caminho_aumentante_global!(ic, ih, op_h, ch, bfs_token, bfs_queue,
                                                         vis_hosp, vis_cand, parent_hosp_c, parent_cand_h,
                                                         matched_cands, cand_hosps, op_h_no_cand,
                                                         hosp_na_rede, res_hosp, cap_vec, hosp_ativos, match_cand)
                        F += Int32(1)
                    end
                end
                if t_end >= q_h && F <= t_end - q_h
                    if t_end < m; corte_pos = t_end; end
                    break
                end
                t = t_end + 1
            end
            @inbounds for ihp in hosp_ativos
                hosp_na_rede[ihp] = false; res_hosp[ihp] = Int32(0); empty!(matched_cands[ihp])
            end
            if corte_pos > 0
                n_rem = m - corte_pos
                @inbounds for pos in (corte_pos + 1):m
                    ic_rem = L_c[pos]
                    delete!(par_vistos, (ic_rem, ih))
                    ch = cand_hosps[ic_rem]
                    idx_h = findfirst(x -> x[1] == ih, ch)
                    idx_h !== nothing && deleteat!(ch, idx_h)
                end
                resize!(L_c, corte_pos); resize!(L_r, corte_pos)
                rem_pass += n_rem
            end
        end
        rem_pass == 0 && break
        pass += 1
    end

    return LinhaEleg[
        l for l in linhas_ord
        if (cand_to_idx[l.id_candidato], get(hosp_to_idx, (l.id_curso, l.mod_hospital), Int32(0))) in par_vistos
    ]
end

function salvar_csv_preprocessamento_gephi(linhas_podadas::Vector{LinhaEleg},
                                           ranks::Dict{Tuple{ChaveHosp,Int128},Int64},
                                           capacidade::Dict{ChaveHosp,Int},
                                           arq_pre::String)
    n_p = length(linhas_podadas)
    v_cid     = Vector{Int128}(undef, n_p)
    v_curso   = Vector{Int64}(undef, n_p)
    v_opcao   = Vector{Int8}(undef, n_p)
    v_mod_ins = Vector{String}(undef, n_p)
    v_mod_dst = Vector{String}(undef, n_p)
    v_rank    = Vector{Int64}(undef, n_p)
    v_cap_h   = Vector{Int}(undef, n_p)
    v_nota    = Vector{Float32}(undef, n_p)
    v_nr      = Vector{Float32}(undef, n_p)
    v_nl      = Vector{Float32}(undef, n_p)
    v_nm      = Vector{Float32}(undef, n_p)
    v_ncn     = Vector{Float32}(undef, n_p)
    v_nch     = Vector{Float32}(undef, n_p)

    @inbounds for (i, l) in enumerate(linhas_podadas)
        hosp = (l.id_curso, l.mod_hospital)
        v_cid[i]     = l.id_candidato
        v_curso[i]   = l.id_curso
        v_opcao[i]   = l.opcao
        v_mod_ins[i] = get(INT_TO_MOD, l.mod_inscricao, "AC")
        v_mod_dst[i] = get(INT_TO_MOD, l.mod_hospital, "AC")
        v_rank[i]    = get(ranks, (hosp, l.id_candidato), 0)
        v_cap_h[i]   = get(capacidade, hosp, 0)
        v_nota[i]    = l.nota_geral
        v_nr[i]      = l.nota_r
        v_nl[i]      = l.nota_l
        v_nm[i]      = l.nota_m
        v_ncn[i]     = l.nota_cn
        v_nch[i]     = l.nota_ch
    end

    df_pre = DataFrame(
        ID_CANDIDATO          = v_cid,
        ID_CURSO              = v_curso,
        OPCAO                 = v_opcao,
        MODALIDADE_INSCRICAO  = v_mod_ins,
        MODALIDADE_DESTINO    = v_mod_dst,
        RANK                  = v_rank,
        QT_VAGAS_CONCORRENCIA = v_cap_h,
        NOTA_CANDIDATO        = v_nota,
        NOTA_R                = v_nr,
        NOTA_L                = v_nl,
        NOTA_M                = v_nm,
        NOTA_CN               = v_ncn,
        NOTA_CH               = v_nch
    )
    sort!(df_pre, [:ID_CURSO, :MODALIDADE_DESTINO, :RANK])
    CSV.write(arq_pre, df_pre)
    return df_pre
end

function salvar_nos_e_arestas_gephi(df_vagas::DataFrame, df_pre::DataFrame, arq_nodes::String, arq_edges::String)
    labels_curso = Dict{Int64, String}()
    for r in eachrow(df_vagas)
        cid_c = Int64(r.ID_CURSO)
        haskey(labels_curso, cid_c) && continue
        no_curso  = hasproperty(r, :NO_CURSO)  ? string(r.NO_CURSO)  : "N/A"
        sg_ies    = hasproperty(r, :SG_IES)    ? string(r.SG_IES)    : "N/A"
        no_campus = hasproperty(r, :NO_CAMPUS) ? string(r.NO_CAMPUS) : "N/A"
        labels_curso[cid_c] = "$(no_curso) - $(sg_ies) ($(no_campus))"
    end

    cursos_presentes = sort!(unique(df_pre.ID_CURSO))
    df_nodes = DataFrame(
        Id    = cursos_presentes,
        Label = [get(labels_curso, c, "CURSO $c") for c in cursos_presentes]
    )
    CSV.write(arq_nodes, df_nodes)

    cursos_por_cand_pre = Dict{Int128, Set{Int64}}()
    @inbounds for i in 1:nrow(df_pre)
        push!(get!(cursos_por_cand_pre, df_pre.ID_CANDIDATO[i], Set{Int64}()), df_pre.ID_CURSO[i])
    end

    pesos_edges = Dict{Tuple{Int64,Int64}, Int}()
    for c_set in values(cursos_por_cand_pre)
        if length(c_set) == 2
            cv = collect(c_set)
            u, v = min(cv[1], cv[2]), max(cv[1], cv[2])
            pesos_edges[(u, v)] = get(pesos_edges, (u, v), 0) + 1
        end
    end

    arestas_ord = sort!([(u, v, w) for ((u, v), w) in pesos_edges], by = x -> (x[1], x[2]))
    df_edges = DataFrame(
        Source = [x[1] for x in arestas_ord],
        Target = [x[2] for x in arestas_ord],
        Weight = [x[3] for x in arestas_ord],
        Type   = fill("Undirected", length(arestas_ord))
    )
    CSV.write(arq_edges, df_edges)
    return df_nodes, df_edges, length(cursos_por_cand_pre)
end

function exportar_gephi_pettersson(
        df_vagas::DataFrame,
        linhas::Vector{LinhaEleg},
        capacidade::Dict{ChaveHosp,Int},
        ranks::Dict{Tuple{ChaveHosp,Int128},Int64};
        pasta_gephi::String="AnaliseGephi")

    mkpath(pasta_gephi)
    arq_pre   = joinpath(pasta_gephi, "preProcessamentoPertesson.csv")
    arq_nodes = joinpath(pasta_gephi, "nodesPertesson.csv")
    arq_edges = joinpath(pasta_gephi, "gephi_edgesPertesson.csv")

    println("\n[*] Executando Pré-processamento Global de Pettersson et al. (2021) para exportação Gephi...")
    linhas_podadas = executar_poda_global_gephi(linhas, capacidade, ranks)
    df_pre = salvar_csv_preprocessamento_gephi(linhas_podadas, ranks, capacidade, arq_pre)
    df_nodes, df_edges, n_cands_pre = salvar_nos_e_arestas_gephi(df_vagas, df_pre, arq_nodes, arq_edges)

    println("      • Salvo: $arq_pre ($(nrow(df_pre)) linhas | $n_cands_pre candidatos)")
    println("      • Salvo: $arq_nodes ($(nrow(df_nodes)) nós de cursos)")
    println("      • Salvo: $arq_edges ($(nrow(df_edges)) arestas Undirected | peso total = $(sum(df_edges.Weight)))")
end

function calcular_estatisticas_ociosidade(df_vagas::DataFrame,
                                          capacidade::Dict{ChaveHosp,Int},
                                          ocupacao::Dict{ChaveHosp, Vector{Int128}})
    dict_cursos = Dict{Int64, MetaCursoOciosidade}()
    for r in eachrow(df_vagas)
        cid = Int64(r.ID_CURSO)
        haskey(dict_cursos, cid) && continue
        ies    = hasproperty(r, :SG_IES)    ? string(r.SG_IES)    : "N/A"
        campus = hasproperty(r, :NO_CAMPUS) ? string(r.NO_CAMPUS) : "N/A"
        curso  = hasproperty(r, :NO_CURSO)  ? string(r.NO_CURSO)  : "N/A"
        reg    = inferir_regiao_curso(r)
        dict_cursos[cid] = MetaCursoOciosidade(cid, ies, campus, curso, reg)
    end

    cap_por_curso  = Dict{Int64, Int}()
    aloc_por_curso = Dict{Int64, Int}()
    cap_por_mod    = Dict{String, Int}()
    aloc_por_mod   = Dict{String, Int}()

    for (hosp, cap) in capacidade
        cid     = hosp[1]
        mod_str = get(INT_TO_MOD, hosp[2], "OUTRA")
        n_aloc  = length(get(ocupacao, hosp, Int128[]))

        cap_por_curso[cid]  = get(cap_por_curso, cid, 0) + cap
        aloc_por_curso[cid] = get(aloc_por_curso, cid, 0) + n_aloc

        cap_por_mod[mod_str]  = get(cap_por_mod, mod_str, 0) + cap
        aloc_por_mod[mod_str] = get(aloc_por_mod, mod_str, 0) + n_aloc
    end

    lista_cursos = StatsCursoOciosidade[]
    for (cid, cap) in cap_por_curso
        meta = get(dict_cursos, cid, MetaCursoOciosidade(cid, "N/A", "N/A", "N/A", "Outra"))
        aloc = get(aloc_por_curso, cid, 0)
        ocio = cap - aloc
        taxa = cap > 0 ? (aloc / cap) * 100.0 : 0.0
        push!(lista_cursos, StatsCursoOciosidade(cid, meta.ies, meta.campus, meta.curso, meta.regiao, cap, aloc, ocio, taxa))
    end
    sort!(lista_cursos, by = x -> (-x.ociosas, x.taxa_ocupacao, x.id_curso))

    lista_mods = StatsModOciosidade[]
    for (mod_sigla, cap) in cap_por_mod
        aloc = get(aloc_por_mod, mod_sigla, 0)
        ocio = cap - aloc
        taxa = cap > 0 ? (ocio / cap) * 100.0 : 0.0
        desc = get(DESCRICAO_MODALIDADES, mod_sigla, "Vagas reservadas / concorrência diferenciada")
        push!(lista_mods, StatsModOciosidade(mod_sigla, desc, cap, aloc, ocio, taxa))
    end
    sort!(lista_mods, by = x -> (-x.ociosas, -x.taxa_esvaziamento))

    return lista_cursos, lista_mods
end

function escrever_tabelas_ociosidade_txt(lista_cursos::Vector{StatsCursoOciosidade},
                                         lista_mods::Vector{StatsModOciosidade},
                                         arquivo_tab5::String,
                                         arquivo_tab6::String,
                                         arquivo_tab7::String)
    open(arquivo_tab5, "w") do io
        println(io, "Tabela 5: Top 10 cursos com o maior número de vagas ociosas no Brasil - SISU 2023.")
        println(io, rpad("Rank", 6), rpad("ID Curso", 11), rpad("IES", 10), rpad("Campus", 38), rpad("Curso", 45), rpad("Ociosas", 10), "Ocupação (%)")
        println(io, "-"^135)
        for (rank, c) in enumerate(lista_cursos[1:min(10, length(lista_cursos))])
            taxa_str = string(round(c.taxa_ocupacao, digits=2), "%")
            c_campus = length(c.campus) > 36 ? c.campus[1:36] : c.campus
            c_curso  = length(c.curso) > 43 ? c.curso[1:43] : c.curso
            println(io,
                rpad(string(rank), 6),
                rpad(string(c.id_curso), 11),
                rpad(c.ies, 10),
                rpad(c_campus, 38),
                rpad(c_curso, 45),
                rpad(string(c.ociosas), 10),
                taxa_str
            )
        end
        println(io, "-"^135)
        println(io, "Fonte: Elaborado pelo autor.")
    end

    open(arquivo_tab6, "w") do io
        println(io, "Tabela 6: Top 5 cursos com maior ociosidade por macrorregião brasileira.")
        println(io, rpad("Região", 14), rpad("ID Curso", 11), rpad("IES", 10), rpad("Campus", 38), rpad("Curso", 45), rpad("Ociosas", 10), "Ocupação (%)")
        println(io, "-"^140)
        for reg in ["Norte", "Nordeste", "Centro-Oeste", "Sudeste", "Sul"]
            println(io, reg)
            cursos_reg = filter(c -> c.regiao == reg, lista_cursos)
            for c in cursos_reg[1:min(5, length(cursos_reg))]
                taxa_str = string(round(c.taxa_ocupacao, digits=2), "%")
                c_campus = length(c.campus) > 36 ? c.campus[1:36] : c.campus
                c_curso  = length(c.curso) > 43 ? c.curso[1:43] : c.curso
                println(io,
                    rpad("", 14),
                    rpad(string(c.id_curso), 11),
                    rpad(c.ies, 10),
                    rpad(c_campus, 38),
                    rpad(c_curso, 45),
                    rpad(string(c.ociosas), 10),
                    taxa_str
                )
            end
        end
        println(io, "-"^140)
        println(io, "Fonte: Elaborado pelo autor.")
    end

    open(arquivo_tab7, "w") do io
        println(io, "Tabela 7: Modalidades de concorrência com o maior volume de vagas ociosas no cenário nacional.")
        println(io, rpad("Modalidade (Sigla)", 22), rpad("Descrição do Grupo", 75), rpad("Capacidade Total", 18), rpad("Ociosas", 10), "Taxa de Esvaziamento")
        println(io, "-"^145)
        for m in lista_mods
            taxa_str = string(round(m.taxa_esvaziamento, digits=2), "%")
            m_desc = length(m.descricao) > 73 ? m.descricao[1:73] : m.descricao
            println(io,
                rpad(m.sigla, 22),
                rpad(m_desc, 75),
                rpad(string(m.capacidade), 18),
                rpad(string(m.ociosas), 10),
                taxa_str
            )
        end
        println(io, "-"^145)
        println(io, "Fonte: Elaborado pelo autor.")
    end
end

function gerar_grafico_ociosidade_cotas(lista_mods::Vector{StatsModOciosidade}, arquivo_png::String)
    try
        mods_rev = reverse(lista_mods)
        p1 = bar([m.sigla for m in mods_rev], [m.ociosas for m in mods_rev],
                 orientation=:horizontal, title="(a) Vagas Ociosas por Cota",
                 xlabel="Vagas Ociosas", legend=false, color=:steelblue)
        p2 = bar([m.sigla for m in mods_rev], [round(m.taxa_esvaziamento, digits=1) for m in mods_rev],
                 orientation=:horizontal, title="(b) Taxa de Esvaziamento (%)",
                 xlabel="Taxa (%)", legend=false, color=:crimson)
        plt_cotas = plot(p1, p2, layout=(1, 2), size=(1100, 480))
        savefig(plt_cotas, arquivo_png)
    catch _
    end
end

function exportar_json_ociosidade(lista_cursos::Vector{StatsCursoOciosidade},
                                  lista_mods::Vector{StatsModOciosidade},
                                  arquivo_json::String,
                                  n_aloc_ip::Int, n_aloc_sisu::Int, n_aloc_lcf::Int, n_aloc_odf::Int)
    total_cap  = sum(c.capacidade for c in lista_cursos)
    total_aloc = sum(c.alocados for c in lista_cursos)
    total_ocio = sum(c.ociosas for c in lista_cursos)
    tx_geral_ocup = total_cap > 0 ? (total_aloc / total_cap) * 100.0 : 0.0
    tx_geral_ocio = total_cap > 0 ? (total_ocio / total_cap) * 100.0 : 0.0

    open(arquivo_json, "w") do io
        println(io, "{")
        println(io, "  \"total_capacidade\": ", total_cap, ",")
        println(io, "  \"total_alocados\": ", total_aloc, ",")
        println(io, "  \"total_ociosas\": ", total_ocio, ",")
        println(io, "  \"taxa_geral_ocupacao\": ", round(tx_geral_ocup, digits=2), ",")
        println(io, "  \"taxa_geral_ociosidade\": ", round(tx_geral_ocio, digits=2), ",")
        println(io, "  \"comparativo_algoritmos\": {")
        println(io, "    \"ip_local\": ", n_aloc_ip, ",")
        println(io, "    \"sisu_padrao\": ", n_aloc_sisu, ",")
        println(io, "    \"lcf_maxhrt\": ", n_aloc_lcf, ",")
        println(io, "    \"odf_maxhrt\": ", n_aloc_odf)
        println(io, "  },")

        println(io, "  \"modalidades\": [")
        for (i, m) in enumerate(lista_mods)
            comma = i < length(lista_mods) ? "," : ""
            println(io, "    {\"sigla\": \"", m.sigla, "\", \"descricao\": \"", escape_string(m.descricao), "\", \"capacidade\": ", m.capacidade, ", \"alocados\": ", m.alocados, ", \"ociosas\": ", m.ociosas, ", \"taxa_esvaziamento\": ", round(m.taxa_esvaziamento, digits=2), "}", comma)
        end
        println(io, "  ],")

        top10_c = lista_cursos[1:min(10, length(lista_cursos))]
        println(io, "  \"top10_nacional\": [")
        for (i, c) in enumerate(top10_c)
            comma = i < length(top10_c) ? "," : ""
            println(io, "    {\"rank\": ", i, ", \"id_curso\": ", c.id_curso, ", \"ies\": \"", escape_string(c.ies), "\", \"campus\": \"", escape_string(c.campus), "\", \"curso\": \"", escape_string(c.curso), "\", \"regiao\": \"", escape_string(c.regiao), "\", \"capacidade\": ", c.capacidade, ", \"alocados\": ", c.alocados, ", \"ociosas\": ", c.ociosas, ", \"taxa_ocupacao\": ", round(c.taxa_ocupacao, digits=2), "}", comma)
        end
        println(io, "  ],")

        reg_order = ["Sul", "Nordeste", "Sudeste", "Centro-Oeste", "Norte"]
        reg_cap_map  = Dict{String, Int}()
        reg_aloc_map = Dict{String, Int}()
        reg_ocio_map = Dict{String, Int}()
        for c in lista_cursos
            reg_cap_map[c.regiao]  = get(reg_cap_map, c.regiao, 0) + c.capacidade
            reg_aloc_map[c.regiao] = get(reg_aloc_map, c.regiao, 0) + c.alocados
            reg_ocio_map[c.regiao] = get(reg_ocio_map, c.regiao, 0) + c.ociosas
        end
        println(io, "  \"regioes\": [")
        for (i, r) in enumerate(reg_order)
            c_val = get(reg_cap_map, r, 0)
            a_val = get(reg_aloc_map, r, 0)
            o_val = get(reg_ocio_map, r, 0)
            tx = c_val > 0 ? round((o_val / c_val) * 100.0, digits=2) : 0.0
            comma = i < length(reg_order) ? "," : ""
            println(io, "    {\"regiao\": \"", r, "\", \"capacidade\": ", c_val, ", \"alocados\": ", a_val, ", \"ociosas\": ", o_val, ", \"taxa_ociosidade\": ", tx, "}", comma)
        end
        println(io, "  ]")
        println(io, "}")
    end
end

function exportar_relatorios_ociosidade(df_vagas::DataFrame, capacidade::Dict{ChaveHosp,Int}, ocupacao::Dict{ChaveHosp, Vector{Int128}};
                                        arquivo_tab5::String="tabela5_top10_ociosidade_nacional.txt",
                                        arquivo_tab6::String="tabela6_top5_ociosidade_regional.txt",
                                        arquivo_tab7::String="tabela7_ociosidade_modalidades.txt",
                                        arquivo_png::String="grafico_ociosidade_cotas.png",
                                        arquivo_json::String="dados_ociosidade.json",
                                        n_aloc_ip::Int=0,
                                        n_aloc_sisu::Int=0,
                                        n_aloc_lcf::Int=0,
                                        n_aloc_odf::Int=0)
    lista_cursos, lista_mods = calcular_estatisticas_ociosidade(df_vagas, capacidade, ocupacao)
    escrever_tabelas_ociosidade_txt(lista_cursos, lista_mods, arquivo_tab5, arquivo_tab6, arquivo_tab7)
    gerar_grafico_ociosidade_cotas(lista_mods, arquivo_png)
    exportar_json_ociosidade(lista_cursos, lista_mods, arquivo_json, n_aloc_ip, n_aloc_sisu, n_aloc_lcf, n_aloc_odf)

    pasta_saida = dirname(arquivo_json)
    if isempty(pasta_saida); pasta_saida = "."; end
    if isfile("src/gerar_dashboard_html.py")
        try
            run(`python3 src/gerar_dashboard_html.py $pasta_saida`)
        catch _
        end
    end
end
