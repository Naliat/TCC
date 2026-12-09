function indexar_cluster_pettersson(linhas_ativas::Vector{LinhaEleg},
                                    vagas_cluster::Dict{ChaveHosp, Int64},
                                    ranks::Dict{Tuple{ChaveHosp, Int128}, Int64})
    hosp_list = ChaveHosp[]
    hosp_to_idx = Dict{ChaveHosp, Int32}()
    for (h, cap) in vagas_cluster
        if cap > 0
            push!(hosp_list, h)
            hosp_to_idx[h] = Int32(length(hosp_list))
        end
    end
    n_hosp = length(hosp_list)
    cap_vec = Int32[Int32(vagas_cluster[h]) for h in hosp_list]

    cand_list = Int128[]
    cand_to_idx = Dict{Int128, Int32}()
    par_vistos = Set{Tuple{Int32, Int32}}()
    cand_hosps = Vector{Tuple{Int32, Int8}}[]
    por_hosp_temp = [LinhaEleg[] for _ in 1:n_hosp]

    for l in linhas_ativas
        ih = get(hosp_to_idx, (l.id_curso, l.mod_hospital), Int32(0))
        ih == 0 && continue
        ic = get(cand_to_idx, l.id_candidato, Int32(0))
        if ic == 0
            push!(cand_list, l.id_candidato)
            ic = Int32(length(cand_list))
            cand_to_idx[l.id_candidato] = ic
            push!(cand_hosps, Tuple{Int32, Int8}[])
        end
        chave = (ic, ih)
        if !(chave in par_vistos)
            push!(par_vistos, chave)
            push!(cand_hosps[ic], (ih, l.opcao))
            push!(por_hosp_temp[ih], l)
        end
    end

    hosp_cands = [Int32[] for _ in 1:n_hosp]
    hosp_ranks = [Int64[] for _ in 1:n_hosp]

    for ih in 1:n_hosp
        grupo = por_hosp_temp[ih]
        isempty(grupo) && continue
        sort!(grupo)
        h = hosp_list[ih]
        resize!(hosp_cands[ih], length(grupo))
        resize!(hosp_ranks[ih], length(grupo))
        @inbounds for (pos, l) in enumerate(grupo)
            ic = cand_to_idx[l.id_candidato]
            hosp_cands[ih][pos] = ic
            hosp_ranks[ih][pos] = get(ranks, (h, l.id_candidato), Int64(pos))
        end
        empty!(grupo)
    end

    return hosp_list, hosp_to_idx, cap_vec, cand_list, cand_to_idx, par_vistos, cand_hosps, hosp_cands, hosp_ranks
end

function tentar_alocacao_direta_fluxo!(ic::Int32, lim_k::Int32, ch::Vector{Tuple{Int32, Int8}},
                                       hosp_na_rede::BitVector, res_hosp::Vector{Int32},
                                       cap_vec::Vector{Int32}, hosp_ativos::Vector{Int32},
                                       match_cand::Vector{Int32}, matched_cands::Vector{Vector{Int32}})
    @inbounds for k_idx in 1:lim_k
        ihp = ch[k_idx][1]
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

function aplicar_caminho_aumentante!(hosp_livre::Int32, ic::Int32,
                                     res_hosp::Vector{Int32}, parent_hosp_c::Vector{Int32},
                                     parent_cand_h::Vector{Int32}, matched_cands::Vector{Vector{Int32}},
                                     match_cand::Vector{Int32})
    res_hosp[hosp_livre] -= Int32(1)
    cur_h = hosp_livre
    @inbounds while true
        c_node = parent_hosp_c[cur_h]
        push!(matched_cands[cur_h], c_node)
        if c_node == ic
            match_cand[ic] = cur_h
            break
        end
        prev_h = parent_cand_h[c_node]
        mc = matched_cands[prev_h]
        idx_rem = findfirst(==(c_node), mc)
        if idx_rem !== nothing
            mc[idx_rem] = mc[end]
            pop!(mc)
        end
        match_cand[c_node] = cur_h
        cur_h = prev_h
    end
end

function buscar_caminho_aumentante_cluster!(ic::Int32, lim_k::Int32, ch::Vector{Tuple{Int32, Int8}},
                                            bfs_token::Int32, bfs_queue::Vector{Int32},
                                            vis_hosp::Vector{Int32}, vis_cand::Vector{Int32},
                                            parent_hosp_c::Vector{Int32}, parent_cand_h::Vector{Int32},
                                            matched_cands::Vector{Vector{Int32}}, cand_hosps::Vector{Vector{Tuple{Int32, Int8}}},
                                            pos_h_no_cand::Vector{Int32}, hosp_na_rede::BitVector,
                                            res_hosp::Vector{Int32}, cap_vec::Vector{Int32},
                                            hosp_ativos::Vector{Int32}, match_cand::Vector{Int32})
    empty!(bfs_queue)
    hosp_livre = Int32(0)

    @inbounds for k_idx in 1:lim_k
        ihp = ch[k_idx][1]
        if vis_hosp[ihp] != bfs_token
            vis_hosp[ihp] = bfs_token
            parent_hosp_c[ihp] = ic
            push!(bfs_queue, ihp)
        end
    end

    head = 1
    @inbounds while hosp_livre == 0 && head <= length(bfs_queue)
        u_h = bfs_queue[head]
        head += 1
        for c_prev in matched_cands[u_h]
            vis_cand[c_prev] == bfs_token && continue
            vis_cand[c_prev] = bfs_token
            parent_cand_h[c_prev] = u_h
            ch_prev = cand_hosps[c_prev]
            lim_prev = pos_h_no_cand[c_prev] - Int32(1)
            for k_idx in 1:lim_prev
                v_h = ch_prev[k_idx][1]
                if !hosp_na_rede[v_h]
                    hosp_na_rede[v_h] = true
                    res_hosp[v_h] = cap_vec[v_h]
                    push!(hosp_ativos, v_h)
                end
                if vis_hosp[v_h] != bfs_token
                    vis_hosp[v_h] = bfs_token
                    parent_hosp_c[v_h] = c_prev
                    if res_hosp[v_h] > 0
                        hosp_livre = v_h
                        break
                    end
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

function podar_caudas_hospitais_cluster!(n_hosp::Int, hosp_cands::Vector{Vector{Int32}},
                                         hosp_ranks::Vector{Vector{Int64}}, cap_vec::Vector{Int32},
                                         cand_hosps::Vector{Vector{Tuple{Int32, Int8}}},
                                         par_vistos::Set{Tuple{Int32, Int32}},
                                         res_hosp::Vector{Int32}, hosp_na_rede::BitVector,
                                         hosp_ativos::Vector{Int32}, matched_cands::Vector{Vector{Int32}},
                                         match_cand::Vector{Int32}, pos_h_no_cand::Vector{Int32},
                                         vis_hosp::Vector{Int32}, vis_cand::Vector{Int32},
                                         parent_hosp_c::Vector{Int32}, parent_cand_h::Vector{Int32},
                                         bfs_queue::Vector{Int32}, bfs_token_ref::Base.RefValue{Int32})
    removidos = 0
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
            p_ih = Int32(0)
            for k_idx in 1:length(ch)
                if ch[k_idx][1] == ih
                    p_ih = Int32(k_idx)
                    break
                end
            end
            pos_h_no_cand[ic] = p_ih
            match_cand[ic] = Int32(0)
        end

        t = 1
        while t <= m
            r_atual = L_r[t]
            t_end = t
            @inbounds while t_end < m && L_r[t_end + 1] == r_atual
                t_end += 1
            end

            for pos in t:t_end
                ic = L_c[pos]
                ch = cand_hosps[ic]
                lim_k = pos_h_no_cand[ic] - Int32(1)
                lim_k <= 0 && continue

                if tentar_alocacao_direta_fluxo!(ic, lim_k, ch, hosp_na_rede, res_hosp, cap_vec, hosp_ativos, match_cand, matched_cands)
                    F += Int32(1)
                    continue
                end

                bfs_token_ref[] += Int32(1)
                if buscar_caminho_aumentante_cluster!(ic, lim_k, ch, bfs_token_ref[], bfs_queue,
                                                      vis_hosp, vis_cand, parent_hosp_c, parent_cand_h,
                                                      matched_cands, cand_hosps, pos_h_no_cand,
                                                      hosp_na_rede, res_hosp, cap_vec, hosp_ativos, match_cand)
                    F += Int32(1)
                end
            end

            if t_end >= q_h && F <= t_end - q_h
                if t_end < m
                    corte_pos = t_end
                end
                break
            end

            t = t_end + 1
        end

        @inbounds for ihp in hosp_ativos
            hosp_na_rede[ihp] = false
            res_hosp[ihp] = Int32(0)
            empty!(matched_cands[ihp])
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
            resize!(L_c, corte_pos)
            resize!(L_r, corte_pos)
            removidos += n_rem
        end
    end
    return removidos
end

function podar_segunda_opcao_candidatos!(n_cand::Int, cand_hosps::Vector{Vector{Tuple{Int32, Int8}}},
                                         cap_vec::Vector{Int32}, hosp_cands::Vector{Vector{Int32}},
                                         hosp_ranks::Vector{Vector{Int64}}, par_vistos::Set{Tuple{Int32, Int32}},
                                         vis_cand::Vector{Int32}, bfs_token_ref::Base.RefValue{Int32})
    removidos = 0
    for ic in Int32(1):Int32(n_cand)
        ch = cand_hosps[ic]
        len_ch = length(ch)
        len_ch <= 1 && continue

        ult_op1 = 0
        @inbounds for k_idx in 1:len_ch
            if ch[k_idx][2] == Int8(1)
                ult_op1 = k_idx
            end
        end
        (ult_op1 == 0 || ult_op1 == len_ch) && continue

        bfs_token_ref[] += Int32(1)
        tok = bfs_token_ref[]
        n_comp_unicos = Int32(0)
        cap_acum = Int32(0)
        garantido_op1 = false

        @inbounds for k_idx in 1:ult_op1
            ih = ch[k_idx][1]
            q_h = cap_vec[ih]
            cap_acum += q_h
            L_c = hosp_cands[ih]
            L_r = hosp_ranks[ih]
            pos_ic = findfirst(==(ic), L_c)
            pos_ic === nothing && continue
            r_ic = L_r[pos_ic]
            fim_empate = pos_ic
            while fim_empate < length(L_r) && L_r[fim_empate + 1] == r_ic
                fim_empate += 1
            end
            if fim_empate - 1 <= q_h - 1
                garantido_op1 = true
                break
            end
            for p in 1:fim_empate
                c_other = L_c[p]
                c_other == ic && continue
                if vis_cand[c_other] != tok
                    vis_cand[c_other] = tok
                    n_comp_unicos += Int32(1)
                end
            end
            if n_comp_unicos <= cap_acum - 1
                garantido_op1 = true
                break
            end
        end

        if garantido_op1
            n_rem_c = len_ch - ult_op1
            @inbounds for k_idx in len_ch:-1:(ult_op1 + 1)
                ih_rem = ch[k_idx][1]
                delete!(par_vistos, (ic, ih_rem))
                L_c = hosp_cands[ih_rem]
                L_r = hosp_ranks[ih_rem]
                pos_c = findfirst(==(ic), L_c)
                if pos_c !== nothing
                    deleteat!(L_c, pos_c)
                    deleteat!(L_r, pos_c)
                end
            end
            resize!(ch, ult_op1)
            removidos += n_rem_c
        end
    end
    return removidos
end

function poda_fluxo_pettersson!(
        linhas_ativas::Vector{LinhaEleg},
        vagas_cluster::Dict{ChaveHosp, Int64},
        ranks::Dict{Tuple{ChaveHosp, Int128}, Int64};
        max_passes::Int = 50)

    isempty(linhas_ativas) && return linhas_ativas, 0, 0, 0
    ordenar_linhas_canonicamente!(linhas_ativas)

    hosp_list, hosp_to_idx, cap_vec, cand_list, cand_to_idx, par_vistos, cand_hosps, hosp_cands, hosp_ranks =
        indexar_cluster_pettersson(linhas_ativas, vagas_cluster, ranks)

    n_hosp = length(hosp_list)
    n_hosp == 0 && return LinhaEleg[], 0, 0, 0
    n_cand = length(cand_list)
    n_pares_iniciais = length(par_vistos)
    n_pares_iniciais == 0 && return LinhaEleg[], 0, 0, 0

    res_hosp      = zeros(Int32, n_hosp)
    hosp_na_rede  = falses(n_hosp)
    hosp_ativos   = Int32[]
    matched_cands = [Int32[] for _ in 1:n_hosp]
    match_cand    = zeros(Int32, n_cand)
    pos_h_no_cand = zeros(Int32, n_cand)
    vis_hosp      = zeros(Int32, n_hosp)
    vis_cand      = zeros(Int32, n_cand)
    parent_hosp_c = zeros(Int32, n_hosp)
    parent_cand_h = zeros(Int32, n_cand)
    bfs_queue     = Int32[]
    bfs_token_ref = Ref{Int32}(Int32(0))

    pass = 1
    while pass <= max_passes
        rem_a = podar_caudas_hospitais_cluster!(
            n_hosp, hosp_cands, hosp_ranks, cap_vec, cand_hosps, par_vistos,
            res_hosp, hosp_na_rede, hosp_ativos, matched_cands, match_cand, pos_h_no_cand,
            vis_hosp, vis_cand, parent_hosp_c, parent_cand_h, bfs_queue, bfs_token_ref
        )
        rem_b = podar_segunda_opcao_candidatos!(
            n_cand, cand_hosps, cap_vec, hosp_cands, hosp_ranks, par_vistos, vis_cand, bfs_token_ref
        )
        (rem_a + rem_b) == 0 && break
        pass += 1
    end

    linhas_podadas = Vector{LinhaEleg}()
    sizehint!(linhas_podadas, length(par_vistos))
    par_adicionado = Set{Tuple{Int32, Int32}}()
    sizehint!(par_adicionado, length(par_vistos))

    for l in linhas_ativas
        ih = get(hosp_to_idx, (l.id_curso, l.mod_hospital), Int32(0))
        ih == 0 && continue
        ic = get(cand_to_idx, l.id_candidato, Int32(0))
        ic == 0 && continue
        chave = (ic, ih)
        if (chave in par_vistos) && !(chave in par_adicionado)
            push!(par_adicionado, chave)
            push!(linhas_podadas, l)
        end
    end

    return linhas_podadas, n_pares_iniciais, length(linhas_podadas), pass
end

function construir_preferencias_cluster(linhas_ativas::Vector{LinhaEleg}, vagas_cluster::Dict{ChaveHosp,Int64})
    prefs     = Dict{Int128, Vector{ChaveHosp}}()
    prefs_set = Dict{Int128, Set{ChaveHosp}}()
    for l in linhas_ativas
        hosp = (l.id_curso, l.mod_hospital)
        haskey(vagas_cluster, hosp) || continue
        s = get!(prefs_set, l.id_candidato, Set{ChaveHosp}())
        if !(hosp in s)
            push!(s, hosp)
            push!(get!(prefs, l.id_candidato, ChaveHosp[]), hosp)
        end
    end
    empty!(prefs_set)

    P_h = Dict{ChaveHosp, Vector{Int128}}()
    for (cid, lista) in prefs
        for hosp in lista
            push!(get!(P_h, hosp, Int128[]), cid)
        end
    end
    E = [(cid, hosp) for (cid, lista) in prefs for hosp in lista]
    return prefs, P_h, E
end

function criar_modelo_otimizacao(limite_tempo_inicial::Float64)
    if SOLVER_PADRAO == :gurobi
        env = obter_gurobi_env()
        model = Model(() -> Gurobi.Optimizer(env))
        set_silent(model)
        set_time_limit_sec(model, limite_tempo_inicial)
        set_attribute(model, "Threads", 0)
        set_attribute(model, "SoftMemLimit", 8.0)
        return model
    else
        model = Model(HiGHS.Optimizer)
        set_silent(model)
        set_time_limit_sec(model, limite_tempo_inicial)
        return model
    end
end

function montar_restricoes_maxhrt!(model::Model, E::Vector{Tuple{Int128, ChaveHosp}},
                                   prefs::Dict{Int128, Vector{ChaveHosp}},
                                   P_h::Dict{ChaveHosp, Vector{Int128}},
                                   vagas_cluster::Dict{ChaveHosp, Int64},
                                   ranks::Dict{Tuple{ChaveHosp, Int128}, Int64})
    @variable(model, x[(cid, hosp) in E], Bin)
    @objective(model, Max, sum(x[(cid, hosp)] for (cid, hosp) in E))

    for (cid, lista) in prefs
        @constraint(model, sum(x[(cid, hosp)] for hosp in lista) <= 1)
    end

    for (hosp, cap) in vagas_cluster
        haskey(P_h, hosp) || continue
        @constraint(model, sum(x[(cid, hosp)] for cid in P_h[hosp]) <= cap)
    end

    for (cid, hosp) in E
        cap = get(vagas_cluster, hosp, 0)
        cap == 0 && continue

        lista_cid = prefs[cid]
        idx_hosp  = findfirst(==(hosp), lista_cid)
        idx_hosp === nothing && continue

        S        = @views lista_cid[1:idx_hosp]
        rank_cid = get(ranks, (hosp, cid), typemax(Int64))

        expr_S = AffExpr(0.0)
        for q in S
            add_to_expression!(expr_S, x[(cid, q)])
        end

        expr_T = AffExpr(0.0)
        for p in get(P_h, hosp, Int128[])
            if get(ranks, (hosp, p), typemax(Int64)) <= rank_cid
                add_to_expression!(expr_T, x[(p, hosp)])
            end
        end

        @constraint(model, cap * (1 - expr_S) - expr_T <= 0)
    end
    return x
end

function extrair_solucao_ip(model::Model, x, E::Vector{Tuple{Int128, ChaveHosp}}, status_str::String)
    res = Tuple{Int128, Int64, Int8}[]
    if has_values(model)
        for (cid, (curso, mod_int)) in E
            value(x[(cid, (curso, mod_int))]) > 0.5 && push!(res, (cid, curso, mod_int))
        end
    elseif termination_status(model) == MOI.TIME_LIMIT
        status_str = "TIME_LIMIT_SEM_SOL"
    end

    empty!(model)

    n_res      = length(res)
    ids_res    = Vector{Int128}(undef, n_res)
    cursos_res = Vector{Int64}(undef, n_res)
    mods_res   = Vector{Int8}(undef, n_res)
    @inbounds for (i, r) in enumerate(res)
        ids_res[i] = r[1]; cursos_res[i] = r[2]; mods_res[i] = r[3]
    end
    return DataFrame(ID_CANDIDATO=ids_res, ID_CURSO=cursos_res, MOD_INT=mods_res), status_str
end

function ip_local(df_vagas_c::DataFrame, df_cand_c::DataFrame,
                  linhas_c::Vector{LinhaEleg}, ranks::Dict{Tuple{ChaveHosp,Int128},Int64},
                  fronteira::Set{Int128}, opcao_min_global::Dict{Int128,Int8};
                  usar_poda::Bool=USAR_PODA,
                  cluster_id::Int=-1)

    vagas_cluster = Dict{ChaveHosp,Int64}()
    v_cursos = df_vagas_c.ID_CURSO
    v_mods   = df_vagas_c.MOD_INT
    v_vagas  = df_vagas_c.QT_VAGAS_CONCORRENCIA
    @inbounds for i in 1:length(v_cursos)
        vagas_cluster[(v_cursos[i], v_mods[i])] = v_vagas[i]
    end

    isempty(vagas_cluster) && return DataFrame(), "VAZIO", 0.0, false, 0, 0, 0, 0.0, Int64(0)

    linhas_ativas = filter(linhas_c) do l
        if l.mod_hospital != AC_INT && l.mod_inscricao == AC_INT
            return false
        end
        if l.id_candidato in fronteira
            return l.opcao == get(opcao_min_global, l.id_candidato, l.opcao)
        end
        return true
    end
    isempty(linhas_ativas) && return DataFrame(), "VAZIO", 0.0, false, 0, 0, 0, 0.0, Int64(0)

    ordenar_linhas_canonicamente!(linhas_ativas)

    n_pares_ini = 0
    n_pares_fim = 0
    passes_poda = 0
    tempo_poda  = 0.0

    if usar_poda
        t_poda0 = time()
        linhas_ativas, n_pares_ini, n_pares_fim, passes_poda = poda_fluxo_pettersson!(
            linhas_ativas, vagas_cluster, ranks
        )
        tempo_poda = time() - t_poda0
        isempty(linhas_ativas) && return DataFrame(), "VAZIO", 0.0, false, n_pares_ini, 0, passes_poda, tempo_poda, Int64(0)
    end

    prefs, P_h, E = construir_preferencias_cluster(linhas_ativas, vagas_cluster)
    isempty(prefs) && return DataFrame(), "VAZIO", 0.0, false, n_pares_ini, 0, passes_poda, tempo_poda, Int64(0)

    if !usar_poda
        n_pares_ini = length(E)
        n_pares_fim = length(E)
    end

    nnz_est = sum(Int64(length(lista_h)) * Int64(length(lista_h) + 1) ÷ 2 for lista_h in values(P_h); init=Int64(0))

    if length(E) > LIMITE_ARESTAS_RAM || nnz_est > LIMITE_NNZ_RAM
        return DataFrame(), "SKIPPED_SIZE", 0.0, false, n_pares_ini, n_pares_fim, passes_poda, tempo_poda, nnz_est
    end

    limite_tempo_inicial = usar_poda ? 300.0 : 45.0
    model = criar_modelo_otimizacao(limite_tempo_inicial)
    x = montar_restricoes_maxhrt!(model, E, prefs, P_h, vagas_cluster, ranks)

    t0 = time()
    optimize!(model)
    tempo_exec = time() - t0
    status_str = string(termination_status(model))

    passou_limite = false
    if usar_poda && termination_status(model) != MOI.OPTIMAL
        passou_limite = true
        cl_str = cluster_id >= 0 ? "Cluster #$cluster_id" : "Cluster"
        println("\n   ⚠️  [AVISO] $cl_str passou do limite inicial de 300s (status parcial: $status_str após $(round(tempo_exec, digits=1))s).")
        println("   🚀  Quebrando tempo limite: $cl_str continuará rodando com limite estendido de até 24h até achar a solução ótima...")
        set_time_limit_sec(model, 86400.0)
        t1 = time()
        optimize!(model)
        tempo_extra = time() - t1
        tempo_exec += tempo_extra
        status_str = string(termination_status(model))
        println("   ✅  $cl_str finalizou no modo estendido! Tempo extra: $(round(tempo_extra, digits=1))s | Tempo total: $(round(tempo_exec, digits=1))s | Status: $status_str")
    end

    df_res, status_str = extrair_solucao_ip(model, x, E, status_str)
    return df_res, status_str, tempo_exec, passou_limite, n_pares_ini, n_pares_fim, passes_poda, tempo_poda, nnz_est
end
