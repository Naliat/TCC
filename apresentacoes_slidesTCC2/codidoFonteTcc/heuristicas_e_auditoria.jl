function build_fallback_sisu(linhas_por_cid)
    fallback = Dict{Int128, Vector{ChaveHosp}}()
    sizehint!(fallback, length(linhas_por_cid))
    for (cid, linhas) in linhas_por_cid
        op1 = filter(l -> l.opcao == 1, linhas)
        op2 = filter(l -> l.opcao == 2, linhas)
        res = ChaveHosp[]
        for op_linhas in (op1, op2)
            isempty(op_linhas) && continue
            id_curso = op_linhas[1].id_curso

            tem_ac = any(l -> l.mod_hospital == AC_INT, op_linhas)
            if tem_ac
                push!(res, (id_curso, AC_INT))
            end

            nao_ac = filter(l -> l.mod_hospital != AC_INT, op_linhas)
            sort!(nao_ac, by = l -> l.prio_remanejamento)
            for l in nao_ac
                push!(res, (l.id_curso, l.mod_hospital))
            end
        end
        fallback[cid] = res
    end
    return fallback
end

function build_fallback_lcf(linhas_por_cid, razao_por_vaga)
    fallback = Dict{Int128, Vector{ChaveHosp}}()
    sizehint!(fallback, length(linhas_por_cid))
    for (cid, linhas) in linhas_por_cid
        op1 = filter(l -> l.opcao == 1, linhas)
        op2 = filter(l -> l.opcao == 2, linhas)

        res = ChaveHosp[]
        for op_linhas in (op1, op2)
            isempty(op_linhas) && continue
            id_curso = op_linhas[1].id_curso

            tem_ac = any(l -> l.mod_hospital == AC_INT, op_linhas)
            if tem_ac
                push!(res, (id_curso, AC_INT))
            end

            nao_ac = filter(l -> l.mod_hospital != AC_INT, op_linhas)
            sort!(nao_ac, by = l -> get(razao_por_vaga, (l.id_curso, l.mod_hospital), Inf))
            for l in nao_ac
                push!(res, (l.id_curso, l.mod_hospital))
            end
        end
        fallback[cid] = res
    end
    return fallback
end

function build_fallback_odf(linhas_por_cid, deficits)
    fallback = Dict{Int128, Vector{ChaveHosp}}()
    sizehint!(fallback, length(linhas_por_cid))
    for (cid, linhas) in linhas_por_cid
        op1 = filter(l -> l.opcao == 1, linhas)
        op2 = filter(l -> l.opcao == 2, linhas)

        res = ChaveHosp[]
        for op_linhas in (op1, op2)
            isempty(op_linhas) && continue
            id_curso    = op_linhas[1].id_curso
            mod_proprio = op_linhas[1].mod_inscricao

            tem_ac = any(l -> l.mod_hospital == AC_INT, op_linhas)
            if tem_ac
                push!(res, (id_curso, AC_INT))
            end

            if mod_proprio != AC_INT
                propria = filter(l -> l.mod_hospital == mod_proprio, op_linhas)
                for l in propria; push!(res, (l.id_curso, l.mod_hospital)); end
            end

            remanejo = filter(l -> l.mod_hospital != AC_INT && l.mod_hospital != mod_proprio, op_linhas)
            sort!(remanejo, by = l -> (-get(deficits, (l.id_curso, l.mod_hospital), 0), l.prio_remanejamento))
            for l in remanejo; push!(res, (l.id_curso, l.mod_hospital)); end
        end
        fallback[cid] = res
    end
    return fallback
end

function init_gs(fallback, m_base, o_base; modo_maxhrt::Bool=false)
    m = copy(m_base)
    o = Dict{ChaveHosp, Vector{Int128}}(k => copy(v) for (k,v) in o_base)
    fila = Int128[]
    tentativa = Dict{Int128, Int64}()
    sizehint!(tentativa, length(fallback))

    for (cid, lista) in fallback
        isempty(lista) && continue
        hosp_atual = get(m, cid, nothing)
        tentativa[cid] = 1

        if hosp_atual === nothing
            push!(fila, cid)
        elseif !modo_maxhrt && hosp_atual != lista[1]
            push!(fila, cid)
        elseif modo_maxhrt && hosp_atual[1] != lista[1][1]
            push!(fila, cid)
        end
    end
    return m, o, fila, tentativa
end

function desocupar_hospital_anterior!(cid::Int128, matching::Dict{Int128, Union{ChaveHosp,Nothing}},
                                      ocupacao::Dict{ChaveHosp, Vector{Int128}})
    old_hosp = get(matching, cid, nothing)
    if old_hosp !== nothing && haskey(ocupacao, old_hosp)
        idx_rem = findfirst(==(cid), ocupacao[old_hosp])
        idx_rem !== nothing && deleteat!(ocupacao[old_hosp], idx_rem)
    end
end

function encontrar_pior_alocado(ocup::Vector{Int128}, hosp::ChaveHosp,
                                ranks::Dict{Tuple{ChaveHosp,Int128},Int64})
    pior_idx  = 1
    pior_rank = -1
    @inbounds for i in 1:length(ocup)
        r = get(ranks, (hosp, ocup[i]), typemax(Int64))
        if r > pior_rank
            pior_rank = r
            pior_idx  = i
        end
    end
    return pior_idx, pior_rank
end

function gale_shapley_incremental!(
        matching::Dict{Int128, Union{ChaveHosp,Nothing}},
        fila::Vector{Int128},
        fallback_por_cand::Dict{Int128, Vector{ChaveHosp}},
        tentativa_atual::Dict{Int128, Int64},
        capacidade::Dict{ChaveHosp,Int},
        ocupacao::Dict{ChaveHosp, Vector{Int128}},
        ranks::Dict{Tuple{ChaveHosp,Int128},Int64})

    head_idx = 1
    while head_idx <= length(fila)
        cid      = fila[head_idx]
        head_idx += 1

        lista_cand = get(fallback_por_cand, cid, ChaveHosp[])
        idx        = get(tentativa_atual, cid, 1)
        idx > length(lista_cand) && continue

        hosp = lista_cand[idx]

        if get(matching, cid, nothing) == hosp
            tentativa_atual[cid] = idx + 1
            continue
        end

        tentativa_atual[cid] = idx + 1
        cap = get(capacidade, hosp, 0)

        if cap == 0
            push!(fila, cid)
            continue
        end

        ocup     = get!(ocupacao, hosp, Int128[])
        rank_cid = get(ranks, (hosp, cid), typemax(Int64))

        if length(ocup) < cap
            desocupar_hospital_anterior!(cid, matching, ocupacao)
            push!(ocup, cid)
            matching[cid] = hosp
        else
            pior_idx, pior_rank = encontrar_pior_alocado(ocup, hosp, ranks)
            pior = ocup[pior_idx]
            if rank_cid < pior_rank
                desocupar_hospital_anterior!(cid, matching, ocupacao)
                deleteat!(ocup, pior_idx)
                push!(ocup, cid)
                matching[cid]  = hosp
                matching[pior] = nothing
                push!(fila, pior)
            else
                push!(fila, cid)
            end
        end
    end
end

function hospital_bloqueia_candidato(cid::Int128, hosp_pref::ChaveHosp,
                                     capacidade::Dict{ChaveHosp, Int},
                                     ocupacao::Dict{ChaveHosp, Vector{Int128}},
                                     ranks::Dict{Tuple{ChaveHosp, Int128}, Int64})
    cap = get(capacidade, hosp_pref, 0)
    cap == 0 && return false
    ocup = get(ocupacao, hosp_pref, Int128[])
    length(ocup) < cap && return true

    rank_cid = get(ranks, (hosp_pref, cid), typemax(Int64))
    _, pior_rank = encontrar_pior_alocado(ocup, hosp_pref, ranks)
    return rank_cid < pior_rank
end

function candidato_possui_bloqueio(cid::Int128, hosp_atual::Union{ChaveHosp,Nothing},
                                   linhas::Vector{LinhaEleg},
                                   capacidade::Dict{ChaveHosp, Int},
                                   ocupacao::Dict{ChaveHosp, Vector{Int128}},
                                   ranks::Dict{Tuple{ChaveHosp, Int128}, Int64},
                                   modo_maxhrt::Bool)
    isempty(linhas) && return false
    if modo_maxhrt
        opcao_atual = 3
        if hosp_atual !== nothing
            idx = findfirst(l -> (l.id_curso, l.mod_hospital) == hosp_atual, linhas)
            if idx !== nothing; opcao_atual = linhas[idx].opcao; end
        end
        for linha in linhas
            linha.opcao >= opcao_atual && continue
            if hospital_bloqueia_candidato(cid, (linha.id_curso, linha.mod_hospital), capacidade, ocupacao, ranks)
                return true
            end
        end
    else
        idx_atual = length(linhas) + 1
        if hosp_atual !== nothing
            idx_hosp = findfirst(l -> (l.id_curso, l.mod_hospital) == hosp_atual, linhas)
            if idx_hosp !== nothing; idx_atual = idx_hosp; end
        end
        for i in 1:(idx_atual - 1)
            if hospital_bloqueia_candidato(cid, (linhas[i].id_curso, linhas[i].mod_hospital), capacidade, ocupacao, ranks)
                return true
            end
        end
    end
    return false
end

function eliminar_pares_bloqueantes!(
        matching::Dict{Int128, Union{ChaveHosp,Nothing}},
        ocupacao::Dict{ChaveHosp, Vector{Int128}},
        linhas_por_cid::Dict{Int128, Vector{LinhaEleg}},
        fallback::Dict{Int128, Vector{ChaveHosp}},
        tentativa_global::Dict{Int128, Int64},
        capacidade::Dict{ChaveHosp, Int},
        ranks::Dict{Tuple{ChaveHosp, Int128}, Int64};
        modo_maxhrt::Bool = false,
        max_iter::Int = 10)

    for _ in 1:max_iter
        fila_bloq = Int128[]
        for (cid, hosp_atual) in matching
            linhas = get(linhas_por_cid, cid, LinhaEleg[])
            if candidato_possui_bloqueio(cid, hosp_atual, linhas, capacidade, ocupacao, ranks, modo_maxhrt)
                push!(fila_bloq, cid)
            end
        end
        isempty(fila_bloq) && break
        for cid in fila_bloq
            tentativa_global[cid] = 1
        end
        gale_shapley_incremental!(matching, fila_bloq, fallback, tentativa_global, capacidade, ocupacao, ranks)
    end
end

function clone_state(matching, ocupacao)
    m_copy = copy(matching)
    o_copy = Dict{ChaveHosp, Vector{Int128}}(k => copy(v) for (k, v) in ocupacao)
    return m_copy, o_copy
end

function verificar_estabilidade_sisu(matching, ocupacao, linhas_por_cid, capacidade, ranks)
    pares_bloqueantes = 0
    for (cid, hosp_atual) in matching
        linhas = get(linhas_por_cid, cid, LinhaEleg[])
        if candidato_possui_bloqueio(cid, hosp_atual, linhas, capacidade, ocupacao, ranks, false)
            pares_bloqueantes += 1
        end
    end
    return pares_bloqueantes
end

function verificar_estabilidade_maxhrt(matching, ocupacao, linhas_por_cid, capacidade, ranks)
    pares_bloqueantes = 0
    for (cid, hosp_atual) in matching
        linhas = get(linhas_por_cid, cid, LinhaEleg[])
        if candidato_possui_bloqueio(cid, hosp_atual, linhas, capacidade, ocupacao, ranks, true)
            pares_bloqueantes += 1
        end
    end
    return pares_bloqueantes
end

function auditar_alocacao_unica(matching::Dict{Int128, Union{ChaveHosp,Nothing}}, ocupacao::Dict{ChaveHosp, Vector{Int128}})
    contagem_cand = Dict{Int128, Int}()
    for (_, lista) in ocupacao
        for cid in lista
            contagem_cand[cid] = get(contagem_cand, cid, 0) + 1
        end
    end
    falhas_multiplas = count(v -> v > 1, values(contagem_cand))
    alocados = count(!isnothing, values(matching))
    return alocados, falhas_multiplas
end
