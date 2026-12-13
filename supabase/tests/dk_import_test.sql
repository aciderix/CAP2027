-- Tests de public.dk_import (exports Demos Kratos, formats version 1 et 2).
--
-- À lancer sur une base locale où les migrations sont appliquées, jamais sur
-- la production : dk_import remplace le contenu des tables dk_*. Tout se
-- passe dans une transaction annulée à la fin.
--
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/dk_import_test.sql
--
-- Chaque cas lève une exception (et arrête le script) s'il échoue ; le
-- script se termine par « dk_import : tous les tests passent ».

begin;

-- Exports minimaux mais complets : un thème, un candidat, une mesure…
create temp table fx (name text primary key, doc jsonb) on commit drop;
insert into fx values
('programmes_v1', '{
  "meta": {"format": "demos-kratos/programmes", "version": 1, "generatedAt": "2026-12-02T08:15:33Z",
           "contentHash": "p1", "counts": {"themes": 1, "candidates": 1, "measures": 1, "syntheses": 1, "affinities": 0}},
  "themes": [{"id": "t1", "slug": "economie", "label": "Économie", "order": 1, "url": "https://dk/t1"}],
  "candidates": [{"id": "c1", "slug": "cand-un", "fullName": "Cand Un", "party": "P", "shortBio": null,
                  "officialSiteUrl": null, "photoUrl": null, "measureCount": 1, "themeCounts": {"t1": 1}, "url": "https://dk/c1"}],
  "measures": [{"id": "m1", "candidateId": "c1", "title": "T", "description": "D", "exactQuote": "Q",
                "sourceUrl": "https://src", "url": "https://dk/m1", "themeIds": ["t1"]}],
  "syntheses": [{"candidateId": "c1", "scope": "CANDIDATE", "themeId": null, "summary": "S",
                 "keyMeasureIds": ["m1"], "keyFigures": [], "url": "https://dk/s"}],
  "affinities": []}'),
('match_v1', '{
  "meta": {"format": "demos-kratos/match", "version": 1, "generatedAt": "2026-12-02T08:15:33Z",
           "contentHash": "m1", "counts": {"statements": 1, "candidates": 1, "stances": 1}},
  "statements": [{"id": "s1", "text": "Affirmation", "order": 0, "theme": {"id": "t1", "slug": "economie", "label": "Économie"}}],
  "candidates": [{"id": "c1", "slug": "cand-un", "fullName": "Cand Un", "party": "P", "photoUrl": null, "url": "https://dk/c1"}],
  "stances": [{"statementId": "s1", "candidateId": "c1", "stance": "FOR"}]}');

-- Version 2 : photoUrl retiré, explanation ajouté (objet ou null).
insert into fx select 'programmes_v2',
  jsonb_set(jsonb_set(doc, '{meta,version}', '2'), '{meta,contentHash}', '"p2"')
  #- '{candidates,0,photoUrl}'
  from fx where name = 'programmes_v1';
insert into fx select 'match_v2',
  jsonb_set(jsonb_set(jsonb_set(jsonb_set(doc, '{meta,version}', '2'), '{meta,contentHash}', '"m2"'),
    '{statements}', (doc -> 'statements') || '[{"id": "s2", "text": "Deuxième", "order": 1,
                       "theme": {"id": "t1", "slug": "economie", "label": "Économie"}, "explanation": null}]'::jsonb),
    '{meta,counts,statements}', '2')
  #- '{candidates,0,photoUrl}'
  from fx where name = 'match_v1';
update fx set doc = jsonb_set(doc, '{statements,0,explanation}',
                              '{"agree": "Pour, car…", "disagree": "Contre, car…"}')
 where name = 'match_v2';

-- 1. Version 1 : toujours acceptée, inchangée.
do $$
declare r jsonb;
begin
  r := public.dk_import((select doc from fx where name = 'programmes_v1'), 'demos-kratos-programmes-2026-12-02T08-15-33Z.json');
  assert r ->> 'skipped' = 'false', format('programmes v1 : %s', r);
  r := public.dk_import((select doc from fx where name = 'match_v1'), 'demos-kratos-match-2026-12-02T08-15-33Z.json');
  assert r ->> 'skipped' = 'false', format('match v1 : %s', r);
  assert (select explanation from public.dk_match_statements where id = 's1') is null, 'v1 : explanation doit rester null';
  assert (select format_version from public.dk_imports where kind = 'match' order by id desc limit 1) = 1;
end $$;

-- 2. Même contentHash : rien n'est réimporté.
do $$
declare r jsonb;
begin
  r := public.dk_import((select doc from fx where name = 'match_v1'), 'demos-kratos-match-2026-12-02T08-15-33Z.json');
  assert r ->> 'skipped' = 'true', format('réimport identique : %s', r);
end $$;

-- 3. Version 2 : acceptée ; photo_url null ; explanation conservé (objet) ou null.
do $$
declare r jsonb;
begin
  r := public.dk_import((select doc from fx where name = 'programmes_v2'), 'demos-kratos-programmes-2026-12-10T14-11-00Z.json');
  assert r ->> 'skipped' = 'false', format('programmes v2 : %s', r);
  assert (select photo_url from public.dk_candidates where id = 'c1') is null, 'v2 : photo_url doit être null';
  assert (select count(*) from public.dk_measures) = 1, 'v2 : mesures';
  r := public.dk_import((select doc from fx where name = 'match_v2'), 'demos-kratos-match-2026-12-10T14-11-00Z.json');
  assert r ->> 'skipped' = 'false', format('match v2 : %s', r);
  assert (select explanation from public.dk_match_statements where id = 's1')
         = '{"agree": "Pour, car…", "disagree": "Contre, car…"}'::jsonb, 'v2 : explanation objet';
  assert (select explanation from public.dk_match_statements where id = 's2') is null, 'v2 : explanation null';
  assert (select count(*) from public.dk_match_statements) = 2, 'v2 : affirmations';
  assert (select photo_url from public.dk_match_candidates where id = 'c1') is null, 'v2 : photo_url match';
  assert (select format_version from public.dk_imports where kind = 'match' order by id desc limit 1) = 2;
  assert (select format_version from public.dk_imports where kind = 'programmes' order by id desc limit 1) = 2;
end $$;

-- 4. explanation d'un autre type qu'objet : ignoré (null), pas d'échec.
do $$
begin
  perform public.dk_import(
    jsonb_set(jsonb_set((select doc from fx where name = 'match_v2'), '{statements,0,explanation}', '"texte"'),
              '{meta,contentHash}', '"m2-bis"'),
    'demos-kratos-match-2026-12-11T00-00-00Z.json');
  assert (select explanation from public.dk_match_statements where id = 's1') is null, 'explanation non objet';
end $$;

-- 5. Version inconnue ou absente : refusée, rien ne change.
do $$
declare
  v_doc jsonb;
  v_before bigint := (select count(*) from public.dk_imports);
begin
  foreach v_doc in array array[
    jsonb_set((select doc from fx where name = 'match_v2'), '{meta,version}', '3'),
    (select doc from fx where name = 'match_v2') #- '{meta,version}',
    jsonb_set((select doc from fx where name = 'match_v2'), '{meta,version}', 'null')
  ] loop
    begin
      perform public.dk_import(jsonb_set(v_doc, '{meta,contentHash}', '"autre"'), 'demos-kratos-match-2026-12-12T00-00-00Z.json');
      raise exception 'version % acceptée à tort', v_doc -> 'meta' -> 'version';
    exception when raise_exception then
      if sqlerrm not like 'dk_import: version % non supportée' then
        raise;
      end if;
    end;
  end loop;
  assert (select count(*) from public.dk_imports) = v_before, 'un refus ne doit rien enregistrer';
end $$;

-- 6. La colonne refuse une valeur qui n'est pas un objet.
do $$
begin
  begin
    update public.dk_match_statements set explanation = '"x"' where id = 's1';
    raise exception 'contrainte explanation absente';
  exception when check_violation then
    null;
  end;
end $$;

-- 7. Droits : la nouvelle colonne est lisible comme le reste de la table.
do $$
begin
  assert has_column_privilege('anon', 'public.dk_match_statements', 'explanation', 'select'), 'anon : lecture explanation';
  assert not has_function_privilege('anon', 'public.dk_import(jsonb, text)', 'execute'), 'anon ne doit pas importer';
end $$;

select 'dk_import : tous les tests passent' as resultat;
rollback;
