-- Index sur article_candidates(candidate_id).
--
-- La clé primaire (article_id, candidate_id) ne sert pas aux recherches par
-- candidat : l'onglet « Actualités » d'une fiche (CandidatesList) et
-- MyFeed parcouraient toute la table. Avec le volume de posts X, la
-- requête de la fiche dépassait le statement_timeout (57014) pour les
-- candidats les plus cités (Mélenchon : 4 400 articles) et les moins cités
-- (filtre par jointure : parcours de tous les articles), et l'app
-- affichait une liste vide.
create index if not exists article_candidates_candidate_idx
  on public.article_candidates (candidate_id, article_id);
