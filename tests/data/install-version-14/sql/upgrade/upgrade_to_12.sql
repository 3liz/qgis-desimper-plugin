--------------- Add the concentration coefficient + draining time to the results table -----------------
-- IF NOT EXISTS: the migration can be replayed on a database where it has already been applied
ALTER TABLE desimper.resultats_pluie_surface_stockage
    ADD COLUMN IF NOT EXISTS coef_concentration numeric,
    ADD COLUMN IF NOT EXISTS temps_vidange integer
;

COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.coef_concentration IS 'Coefficient de concentration Cc = surface active / surface de stockage, utilisé pour le calcul (identique pour toutes les périodes de retour d''une même surface de stockage)';
COMMENT ON COLUMN desimper.resultats_pluie_surface_stockage.temps_vidange IS 'Temps de vidange de la surface de stockage (en heures).';

-- Update compute_storage_height() to store the concentration coefficient with the results
-- compute_storage_height(integer)
CREATE OR REPLACE FUNCTION desimper.compute_storage_height(id_surface_stockage integer) RETURNS json
    LANGUAGE plpgsql
    AS $$
DECLARE
    id_variante_stockage integer;
    id_secteur integer;
    permeabilite_m_s numeric;
    surface_stockage numeric;
    surface_active numeric;
    nb_surfaces_sans_coef integer;
    coeff_concentration numeric;
    permeabilite_mm_h numeric;
    periode record;
    plage record;
    t_debut integer;
    t_fin integer;
    hauteur numeric;
    hauteur_precedente numeric;
    hauteur_max numeric;
    duree_pic integer;
    nb_periodes integer := 0;
    duree_vidange numeric;
BEGIN

    -- Get the variant, the hydrological sector, the permeability and the storage surface area
    SELECT stockage.fk_id_variante, p.fk_id_secteur_hydrologique, v.permeabilite, stockage.surface_m
    INTO id_variante_stockage, id_secteur, permeabilite_m_s, surface_stockage
    FROM desimper.surfaces_projet AS stockage
    JOIN desimper.variantes AS v ON v.id = stockage.fk_id_variante
    JOIN desimper.projets AS p ON p.id = v.fk_id_projet
    WHERE stockage.id = id_surface_stockage;

    -- Check the input data
    IF id_variante_stockage IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface de stockage passée en paramètre n''existe pas'
        );
    END IF;

    -- Remove the previous results of the storage surface (also when the computation fails below,
    -- so that no outdated result is kept)
    DELETE FROM desimper.resultats_pluie_surface_stockage AS r
    WHERE r.fk_id_surface_stockage = id_surface_stockage;

    IF NOT EXISTS (
        SELECT 1 FROM desimper.bassins_apport AS ba WHERE ba.fk_id_surface = id_surface_stockage
    ) THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface de stockage n''a pas de bassin d''apport'
        );
    END IF;
    IF id_secteur IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Le projet n''a pas de secteur hydrologique'
        );
    END IF;
    IF permeabilite_m_s IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La variante n''a pas de perméabilité'
        );
    END IF;
    IF COALESCE(surface_stockage, 0) <= 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'La surface de stockage est nulle'
        );
    END IF;

    -- Active surface A = sum of (surface x runoff coefficient) of the active surfaces
    -- of all the "bassins_apport" of the storage surface, plus the storage surface itself (added below)
    SELECT
        SUM(sa.surface_m * nr.coef_ruissellement),
        COUNT(*) FILTER (WHERE nr.coef_ruissellement IS NULL)
    INTO surface_active, nb_surfaces_sans_coef
    FROM desimper.surfaces_actives AS sa
    JOIN desimper.bassins_apport AS ba ON ba.id = sa.fk_id_bassin_apport
    JOIN desimper.surfaces_projet AS sp ON sp.id = sa.fk_id_surface
    JOIN desimper.nomenclature_revetements AS nr ON nr.code = sp.fk_revetements
    WHERE ba.fk_id_surface = id_surface_stockage;

    IF nb_surfaces_sans_coef > 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', format('%s surface(s) active(s) sans coefficient de ruissellement', nb_surfaces_sans_coef)
        );
    END IF;
    IF surface_active IS NULL THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Les bassins d''apport de la surface de stockage n''ont pas de surface active'
        );
    END IF;

    -- The rain falling directly on the storage surface is entirely stored: runoff coefficient = 1.
    -- The "bassins d'apport" cannot cover a storage surface (see aa_before_insert_or_update()),
    -- so it is not already counted in their active surfaces.
    surface_active = surface_active + surface_stockage * 1;

    -- Concentration coefficient Cc = A / Sp, and permeability converted from m/s to mm/h
    coeff_concentration = surface_active / surface_stockage;
    permeabilite_mm_h = permeabilite_m_s * 1000 * 3600;

    -- Loop through the return periods available for the hydrological sector
    FOR periode IN
        SELECT DISTINCT nm.periode_retour
        FROM desimper.nomenclature_montana AS nm
        WHERE nm.fk_id_secteur_hydrologique = id_secteur
        ORDER BY nm.periode_retour
    LOOP
        hauteur_max = NULL;
        duree_pic = NULL;
        t_debut = 1;

        -- Loop through the rain duration ranges of the return period, from the shortest to the
        -- longest. A range is used from the end of the previous one up to fin_duree_pluie:
        -- the first range starts at 1 minute, and the last one is extended up to 2880 minutes
        FOR plage IN
            SELECT
                nm.a,
                nm.b,
                CASE
                    WHEN LEAD(nm.debut_duree_pluie) OVER (ORDER BY nm.debut_duree_pluie) IS NULL THEN 2880
                    ELSE LEAST(nm.fin_duree_pluie, 2880)
                END AS t_fin
            FROM desimper.nomenclature_montana AS nm
            WHERE nm.fk_id_secteur_hydrologique = id_secteur
            AND nm.periode_retour = periode.periode_retour
            ORDER BY nm.debut_duree_pluie
        LOOP
            t_fin = plage.t_fin;
            hauteur_precedente = NULL;
            FOR t IN t_debut..t_fin LOOP
                hauteur = plage.a * power(t, 1 - plage.b) * coeff_concentration
                    - permeabilite_mm_h * t / 60;

                -- H decreases: the maximum of this range is reached
                EXIT WHEN hauteur < hauteur_precedente;

                IF hauteur_max IS NULL OR hauteur > hauteur_max THEN
                    hauteur_max = hauteur;
                    duree_pic = t;
                END IF;
                hauteur_precedente = hauteur;
            END LOOP;

            t_debut = t_fin + 1;
        END LOOP;

        -- compute the draining time of the storage surface
        duree_vidange = ((hauteur_max/1000*surface_stockage)/(permeabilite_m_s*surface_stockage))/60/60; -- in hours

        -- Store the maximum height to store of the return period and the duration to reach it
        IF hauteur_max IS NOT NULL THEN
            INSERT INTO desimper.resultats_pluie_surface_stockage
                (fk_id_surface_stockage, periode_retour, hauteur_a_stocker, temps_pic, coef_concentration, temps_vidange)
            VALUES
                (id_surface_stockage, periode.periode_retour, round(hauteur_max, 2), duree_pic, round(coeff_concentration, 2), round(duree_vidange));
            nb_periodes = nb_periodes + 1;
        END IF;
    END LOOP;

    -- Refresh the statistics of the table after the DELETE and the INSERT
    ANALYZE desimper.resultats_pluie_surface_stockage;

    IF nb_periodes = 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Aucun coefficient de Montana exploitable pour le secteur hydrologique du projet'
        );
    END IF;

    RETURN json_build_object(
        'status', 'success',
        'message', 'ok'
    );

END;
$$;

-- Fill the new column for the existing results: compute again every storage surface
-- (= every surface having at least one "bassin d'apport")
DO $$
DECLARE
    id_stockage integer;
BEGIN
    FOR id_stockage IN
        SELECT DISTINCT ba.fk_id_surface
        FROM desimper.bassins_apport AS ba
    LOOP
        PERFORM desimper.compute_storage_height(id_stockage);
    END LOOP;
END;
$$;


------------------ Add the function duplicating a variant -------------------------
-- dupliquer_variante(integer, text, text)
-- OR REPLACE: the migration can be replayed
CREATE OR REPLACE FUNCTION desimper.dupliquer_variante(
    id_variante integer,
    nouveau_libelle text,
    login_utilisateur text DEFAULT NULL
) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    variante_source record;
    surface_source record;
    id_nouvelle_variante integer;
    id_nouvelle_surface integer;
    -- Matching between the id of each source surface and the id of its copy,
    -- as a JSON object {"<source id>": <copy id>}, used to attach the copied "bassins d'apport"
    correspondance_surfaces jsonb := '{}';
BEGIN

    -- Get the variant to duplicate
    SELECT v.fk_id_projet, v.libelle, v.permeabilite, v.hypothese_permeabilite, v.permeabilite_utilisateur
    INTO variante_source
    FROM desimper.variantes AS v
    WHERE v.id = id_variante;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'La variante % n''existe pas.', id_variante;
    END IF;

    -- The label of the copy is mandatory: it is given by the user (Lizmap action parameter).
    -- trim() also rejects a label made only of spaces.
    IF nouveau_libelle IS NULL OR trim(nouveau_libelle) = '' THEN
        RAISE EXCEPTION 'Le libellé de la nouvelle variante ne peut pas être vide.';
    END IF;

    -- 1. Copy the variant, in the same project.
    -- etat_initial is forced to false by the trigger set_variantes_etat_initial(),
    -- since the project already has an initial state (the source variant or another one).
    -- The permeability choice (hypothese_permeabilite, permeabilite_utilisateur) is copied:
    -- the trigger function aa_before_insert_or_update() deduces permeabilite from it, as for any variant.
    -- permeabilite itself is also copied, for a variant without choice (hypothese_permeabilite empty).
    INSERT INTO desimper.variantes
        (fk_id_projet, libelle, etat_initial, permeabilite, hypothese_permeabilite, permeabilite_utilisateur, login)
    VALUES
        (variante_source.fk_id_projet, nouveau_libelle, false, variante_source.permeabilite,
         variante_source.hypothese_permeabilite, variante_source.permeabilite_utilisateur, login_utilisateur)
    RETURNING id INTO id_nouvelle_variante;

    -- 2. Copy the surfaces one by one, to remember the id of each copy.
    -- No "bassin d'apport" exists yet in the new variant, so the triggers have nothing to compute here.
    FOR surface_source IN
        SELECT sp.id, sp.fk_id_projet, sp.surface_m, sp.geom, sp.fk_usages_surface, sp.fk_revetements, sp.est_stockage
        FROM desimper.surfaces_projet AS sp
        WHERE sp.fk_id_variante = id_variante
        ORDER BY sp.id
    LOOP
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage, login)
        VALUES
            (surface_source.fk_id_projet, id_nouvelle_variante, surface_source.surface_m, surface_source.geom,
             surface_source.fk_usages_surface, surface_source.fk_revetements, surface_source.est_stockage,
             login_utilisateur)
        RETURNING id INTO id_nouvelle_surface;

        correspondance_surfaces = correspondance_surfaces
            || jsonb_build_object(surface_source.id::text, id_nouvelle_surface);
    END LOOP;

    -- 3. Copy the "bassins d'apport", attached to the copy of their storage surface.
    -- Done after all the surfaces, so that the topology rules see every surface of the new variant.
    -- The triggers of bassins_apport then fill the active surfaces (fill_surfaces_actives())
    -- and the results of the rain method (compute_storage_height()): they are not copied here.
    INSERT INTO desimper.bassins_apport (fk_id_surface, geom, login)
    SELECT
        (correspondance_surfaces ->> ba.fk_id_surface::text)::integer,
        ba.geom,
        login_utilisateur
    FROM desimper.bassins_apport AS ba
    JOIN desimper.surfaces_projet AS stockage ON stockage.id = ba.fk_id_surface
    WHERE stockage.fk_id_variante = id_variante
    ORDER BY ba.id;

    RETURN id_nouvelle_variante;
END;
$$;

COMMENT ON FUNCTION desimper.dupliquer_variante(id_variante integer, nouveau_libelle text, login_utilisateur text) IS 'Duplique une variante dans le même projet, avec ses surfaces et ses bassins d''apport.
Les surfaces actives et les résultats de la méthode des pluies ne sont pas copiés : ils sont recalculés par les triggers.
Le libellé de la nouvelle variante est obligatoire.
Renvoie l''identifiant de la nouvelle variante.';


------------------ Delete the surfaces of a variant with the variant -------------------------
-- Until now, deleting a variant having surfaces failed in SQL: it only worked in Lizmap,
-- because surfaces_projet is set as a "pivot" layer there, so Lizmap deletes the surfaces first.
-- With ON DELETE CASCADE, the database deletes them itself, whatever the client.
-- Their "bassins d'apport", active surfaces and results follow by their own ON DELETE CASCADE.
-- Both actions are done in one ALTER TABLE, so the table is never left without the constraint.
ALTER TABLE desimper.surfaces_projet
    DROP CONSTRAINT fk_variante_surfaces_projet,
    ADD CONSTRAINT fk_variante_surfaces_projet FOREIGN KEY (fk_id_variante) REFERENCES desimper.variantes(id) ON DELETE CASCADE
;

------------------- Let the user enter the permeability of a variant -----------------
-- The variant form proposes the 3 permeability hypotheses of nomenclature_hypotheses_permeabilite
-- and, from now on, a 4th choice "AUTRE" letting the user enter the value himself.
-- The choice is stored in hypothese_permeabilite, the entered value in permeabilite_utilisateur,
-- and the generic trigger function aa_before_insert_or_update() fills permeabilite from them.
-- permeabilite stays the only value read by the computations (compute_storage_height()...),
-- which are therefore not modified.
-- Why not a value "other" in permeabilite itself: the column is numeric (a text cannot be stored),
-- and once the entered value copied into it, the choice "other" would be lost for the next edition.

-- 1. "AUTRE" choice in the nomenclature: no permeability, it is entered for each variant
ALTER TABLE desimper.nomenclature_hypotheses_permeabilite
    ALTER COLUMN permeabilite DROP NOT NULL
;

COMMENT ON COLUMN desimper.nomenclature_hypotheses_permeabilite.permeabilite IS 'Perméabilité du sol (en m/s). Vide pour le choix AUTRE : la valeur est alors saisie dans chaque variante (variantes.permeabilite_utilisateur)';

-- ON CONFLICT: code is unique, the row already exists if the migration is replayed
INSERT INTO desimper.nomenclature_hypotheses_permeabilite (code, libelle, permeabilite)
VALUES ('AUTRE', 'Autre (valeur saisie)', NULL)
ON CONFLICT (code) DO NOTHING
;

-- 2. New columns of the variants
ALTER TABLE desimper.variantes
    ADD COLUMN IF NOT EXISTS hypothese_permeabilite text,
    ADD COLUMN IF NOT EXISTS permeabilite_utilisateur numeric
;

COMMENT ON COLUMN desimper.variantes.hypothese_permeabilite IS 'Code de l''hypothèse de perméabilité choisie (nomenclature_hypotheses_permeabilite), ou AUTRE si la valeur est saisie par l''utilisateur dans permeabilite_utilisateur. La colonne permeabilite en est déduite automatiquement.';

COMMENT ON COLUMN desimper.variantes.permeabilite_utilisateur IS 'Perméabilité du sol saisie par l''utilisateur (en m/s, strictement entre 0 et 1). Obligatoire quand hypothese_permeabilite vaut AUTRE, vide sinon. Elle est reportée dans la colonne permeabilite.';

COMMENT ON COLUMN desimper.variantes.permeabilite IS 'Perméabilité du sol de la variante (en m/s), utilisée pour calculer la hauteur infiltrée. Remplie automatiquement à partir de hypothese_permeabilite (valeur de l''hypothèse, ou permeabilite_utilisateur pour AUTRE).';

-- 3. Existing variants: deduce their choice from their current permeability.
-- A permeability equal to one of the hypotheses gets this hypothesis,
-- any other value becomes an "AUTRE" choice keeping this value.
-- A variant without permeability keeps an empty choice.
-- The generic trigger is disabled meanwhile: it would set modifie_le to now() for every variant.
-- Its permeability rule (step 5) is not needed here: permeabilite already holds the right value.
-- permeabilite itself is not changed, so nothing is recomputed (trigger refresh_bassins_apport).
ALTER TABLE desimper.variantes DISABLE TRIGGER trg_aa_before_insert_or_update;

UPDATE desimper.variantes AS v
SET hypothese_permeabilite = n.code
FROM desimper.nomenclature_hypotheses_permeabilite AS n
WHERE n.permeabilite = v.permeabilite
;

UPDATE desimper.variantes AS v
SET
    hypothese_permeabilite = 'AUTRE',
    permeabilite_utilisateur = v.permeabilite
WHERE v.permeabilite IS NOT NULL
AND v.hypothese_permeabilite IS NULL
;

ALTER TABLE desimper.variantes ENABLE TRIGGER trg_aa_before_insert_or_update;

-- 4. Constraints, added after filling the existing variants (they are checked on the existing rows)
-- PostgreSQL has no ADD CONSTRAINT IF NOT EXISTS: each constraint is first dropped if it exists,
-- in the same ALTER TABLE, so that the migration can be replayed.
ALTER TABLE desimper.variantes
    -- The choice must be one of the nomenclature codes
    DROP CONSTRAINT IF EXISTS fk_hypothese_permeabilite,
    ADD CONSTRAINT fk_hypothese_permeabilite FOREIGN KEY (hypothese_permeabilite)
        REFERENCES desimper.nomenclature_hypotheses_permeabilite(code),
    -- An entered permeability is strictly between 0 and 1 m/s
    DROP CONSTRAINT IF EXISTS variantes_permeabilite_utilisateur_check,
    ADD CONSTRAINT variantes_permeabilite_utilisateur_check
        CHECK (permeabilite_utilisateur > 0 AND permeabilite_utilisateur < 1),
    -- An entered permeability exists if and only if the choice is "AUTRE"
    DROP CONSTRAINT IF EXISTS variantes_permeabilite_utilisateur_autre_check,
    ADD CONSTRAINT variantes_permeabilite_utilisateur_autre_check
        CHECK (
            CASE
                WHEN hypothese_permeabilite = 'AUTRE' THEN permeabilite_utilisateur IS NOT NULL
                ELSE permeabilite_utilisateur IS NULL
            END
        )
;

-- 5. Fill permeabilite from the choice, in the generic trigger function aa_before_insert_or_update()
-- (trigger trg_aa_before_insert_or_update, BEFORE INSERT OR UPDATE): permeabilite is set before
-- the row is written, so the trigger refresh_bassins_apport (AFTER UPDATE, when permeabilite changes)
-- sees the final value. The function is recreated in full: only the PERMEABILITY block is new.
-- aa_before_insert_or_update()
CREATE OR REPLACE FUNCTION desimper.aa_before_insert_or_update() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    newjsonb jsonb;
    -- Topology: label of the edited object, used in the error messages
    libelle_objet text;
    -- Topology: label of the objects it must not overlap, used in the error messages
    libelle_voisins text;
    -- Topology: variant and project of the edited object
    id_variante_objet integer;
    id_projet_objet integer;
    geom_projet geometry;
    -- Topology: geometry of the edited object cut off by the project and by its neighbours
    geom_decoupee geometry;
    -- Topology: union of the objects of the same type and variant intersecting the edited object
    geom_voisins geometry;
BEGIN

    -- Convert record to jsonb to be able to test if a field exists
    newjsonb = to_jsonb(NEW);

    -- CREE_LE / MODIFIE_LE
    IF newjsonb ? 'cree_le' THEN
        IF TG_OP = 'INSERT' THEN
            NEW.cree_le = now()::timestamp(0) without time zone;
        END IF;
    END IF;

    IF newjsonb ? 'modifie_le' THEN
        NEW.modifie_le = now()::timestamp(0) without time zone;
    END IF;

    -- GEOM / COMMUNE PRINCIPALE / SURFACE / SECTEUR HYDROLOGIQUE
    IF newjsonb ? 'geom' THEN
        -- Do not modify the geometry if geom field has not been changed
        IF TG_OP = 'INSERT' OR NOT (
                ST_Equals(OLD.geom, NEW.geom)
                OR
                ST_Equals(NEW.geom, ST_ReducePrecision(NEW.geom, 0.05))
            )
        THEN
            -- Reduce geometry precision
            NEW.geom = ST_ReducePrecision(NEW.geom, 0.05);

            -- Set commune principale
            IF newjsonb ? 'fk_commune_principale' THEN
                SELECT c.code_insee INTO NEW.fk_commune_principale
                FROM desimper.communes AS c
                WHERE ST_Intersects(c.geom, NEW.geom)
                ORDER BY ST_Area(
                    ST_CollectionExtract(
                        ST_Intersection(ST_MakeValid(c.geom), ST_MakeValid(NEW.geom)),
                        3
                    )
                ) DESC
                LIMIT 1;
            END IF;

            -- Set hydrological sector
            IF newjsonb ? 'fk_id_secteur_hydrologique' THEN
                SELECT s.id INTO NEW.fk_id_secteur_hydrologique
                FROM desimper.secteurs_hydrologiques AS s
                WHERE ST_Intersects(s.geom, NEW.geom)
                ORDER BY ST_Area(
                    ST_CollectionExtract(
                        ST_Intersection(ST_MakeValid(s.geom), ST_MakeValid(NEW.geom)),
                        3
                    )
                ) DESC
                LIMIT 1;
            END IF;

            -- Set surface
            IF newjsonb ? 'surface_m' THEN
                NEW.surface_m = ST_Area(NEW.geom);
            END IF;
        END IF;
    END IF;

    -- Set parent project with surfaces
    IF newjsonb ? 'fk_id_projet' AND TG_TABLE_NAME = 'surfaces_projet' THEN
        SELECT p.fk_id_projet INTO NEW.fk_id_projet
        FROM desimper.variantes AS p
        WHERE p.id = NEW.fk_id_variante
        LIMIT 1;
    END IF;

    -- PERMEABILITY (variants only)
    -- permeabilite is deduced from the choice of the user (hypothese_permeabilite):
    -- value of the hypothesis in the nomenclature, or value entered by the user
    -- (permeabilite_utilisateur) for the choice "AUTRE".
    -- permeabilite stays the only value read by the computations (compute_storage_height()...).
    -- Without choice (variant created before version 12, or by a client unaware of the choice),
    -- permeabilite is kept as sent.
    -- Placed before the topology, which returns early for the other tables.
    -- Nested IF: the fields of variantes must only be read for this table (see TOPOLOGY below).
    IF TG_TABLE_NAME = 'variantes' THEN
        IF NEW.hypothese_permeabilite = 'AUTRE' THEN
            -- If the entered value is empty,
            -- the constraint variantes_permeabilite_utilisateur_autre_check rejects the row
            NEW.permeabilite = NEW.permeabilite_utilisateur;
        ELSE
            -- One of the hypotheses, or no choice: an entered value is cleared.
            -- It is not used, may remain in the hidden form field, and would be misleading in the popups.
            NEW.permeabilite_utilisateur = NULL;

            IF NEW.hypothese_permeabilite IS NOT NULL THEN
                SELECT n.permeabilite INTO NEW.permeabilite
                FROM desimper.nomenclature_hypotheses_permeabilite AS n
                WHERE n.code = NEW.hypothese_permeabilite;
            END IF;
        END IF;
    END IF;

    -- TOPOLOGY (surfaces and "bassins d'apport" only)
    -- Done last, on the geometry already snapped on the 5 cm grid.
    -- The fields specific to each table are read in separate blocks:
    -- PL/pgSQL fails on a field that does not exist in the table, even in a condition that is false.
    IF TG_TABLE_NAME NOT IN ('surfaces_projet', 'bassins_apport') THEN
        RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'surfaces_projet' THEN
        libelle_objet = 'La surface';
        libelle_voisins = 'd''autres surfaces';

        -- Nothing to check if neither the geometry nor the variant has changed
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_variante = OLD.fk_id_variante
        THEN
            RETURN NEW;
        END IF;

        id_variante_objet = NEW.fk_id_variante;
    ELSE
        libelle_objet = 'Le bassin d''apport';
        libelle_voisins = 'd''autres bassins d''apport ou des surfaces de stockage';

        -- Nothing to check if neither the geometry nor the storage surface has changed
        IF TG_OP = 'UPDATE'
            AND ST_Equals(NEW.geom, OLD.geom)
            AND NEW.fk_id_surface = OLD.fk_id_surface
        THEN
            RETURN NEW;
        END IF;

        -- The variant of a "bassin d'apport" is the one of its storage surface
        SELECT s.fk_id_variante INTO id_variante_objet
        FROM desimper.surfaces_projet AS s
        WHERE s.id = NEW.fk_id_surface;
    END IF;

    -- Get the project of the variant
    SELECT p.id, ST_MakeValid(p.geom)
    INTO id_projet_objet, geom_projet
    FROM desimper.variantes AS v
    JOIN desimper.projets AS p ON p.id = v.fk_id_projet
    WHERE v.id = id_variante_objet;

    -- Unknown variant or surface: the foreign keys will reject the row, nothing to check here
    IF id_projet_objet IS NULL THEN
        RETURN NEW;
    END IF;

    -- Rule 1: cut off the part outside the project.
    -- Only the polygons are kept: an object touching the project only by its edge gives a line.
    geom_decoupee = ST_Multi(ST_CollectionExtract(ST_Intersection(NEW.geom, geom_projet), 3));

    IF ST_IsEmpty(geom_decoupee) THEN
        RAISE EXCEPTION '% est entièrement en dehors de son projet (projet n°%).',
            libelle_objet, id_projet_objet;
    END IF;

    -- Rules 2 and 3: cut off the part covering other objects of the same type and variant.
    -- The neighbours are not modified: only the edited object is cut.
    -- ST_Intersects uses the spatial index; a neighbour only touching by an edge is merged too,
    -- but removing it changes nothing.
    IF TG_TABLE_NAME = 'surfaces_projet' THEN
        -- Rule 2: surfaces of the same variant
        SELECT ST_Union(s.geom) INTO geom_voisins
        FROM desimper.surfaces_projet AS s
        WHERE s.fk_id_variante = id_variante_objet
        AND s.id IS DISTINCT FROM NEW.id
        AND ST_Intersects(s.geom, geom_decoupee);
    ELSE
        -- Rules 3 and 4: other "bassins d'apport" and storage surfaces of the same variant
        SELECT ST_Union(voisins.geom) INTO geom_voisins
        FROM (
            -- Rule 3: other "bassins d'apport" of the same variant
            SELECT ba.geom
            FROM desimper.bassins_apport AS ba
            JOIN desimper.surfaces_projet AS s ON s.id = ba.fk_id_surface
            WHERE s.fk_id_variante = id_variante_objet
            AND ba.id IS DISTINCT FROM NEW.id
            AND ST_Intersects(ba.geom, geom_decoupee)

            UNION ALL

            -- Rule 4: storage surfaces of the same variant.
            -- The rain falling on a storage surface is already counted by compute_storage_height(),
            -- so a "bassin d'apport" must not cover it, or it would be counted twice.
            -- The own storage surface of the "bassin d'apport" is always excluded,
            -- even if est_stockage has not been checked on it.
            SELECT s.geom
            FROM desimper.surfaces_projet AS s
            WHERE s.fk_id_variante = id_variante_objet
            AND (s.est_stockage OR s.id = NEW.fk_id_surface)
            AND ST_Intersects(s.geom, geom_decoupee)
        ) AS voisins;
    END IF;

    -- geom_voisins is NULL when no neighbour intersects the object
    IF geom_voisins IS NOT NULL THEN
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_Difference(geom_decoupee, geom_voisins), 3));

        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% se trouve entièrement sous % de la même variante.',
                libelle_objet, libelle_voisins;
        END IF;
    END IF;

    -- Apply the cutting only if something has been cut off
    IF NOT ST_Equals(geom_decoupee, NEW.geom) THEN
        -- The points where the edges cross are not on the 5 cm grid:
        -- snap the result again, like any other geometry
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_ReducePrecision(geom_decoupee, 0.05), 3));

        -- A remaining piece thinner than the grid disappears when snapped
        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% est trop petit(e) une fois découpé(e) par le projet et les objets voisins.',
                libelle_objet;
        END IF;

        NEW.geom = geom_decoupee;

        -- The surface has been computed above on the geometry before cutting
        IF TG_TABLE_NAME = 'surfaces_projet' THEN
            NEW.surface_m = ST_Area(NEW.geom);
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

COMMENT ON FUNCTION desimper.aa_before_insert_or_update() IS 'Met automatiquement à jour les champs suivants : cree_le, modifie_le, geom, commune_principale, fk_id_secteur_hydrologique, surface_m.
Pour les variantes, déduit la perméabilité (permeabilite) du choix de l''utilisateur (hypothese_permeabilite) : valeur de l''hypothèse dans nomenclature_hypotheses_permeabilite, ou valeur saisie (permeabilite_utilisateur) pour le choix AUTRE ; sans choix, la perméabilité envoyée est conservée. La valeur saisie est vidée quand le choix n''est pas AUTRE.
Pour les surfaces et les bassins d''apport, applique aussi les règles de topologie :
- la partie de la géométrie en dehors du projet est découpée (erreur si la géométrie est entièrement en dehors) ;
- la partie de la géométrie qui recouvre d''autres objets du même type dans la même variante est découpée ; ces objets voisins ne sont pas modifiés (erreur s''il ne reste rien) ;
- un bassin d''apport est aussi découpé par les surfaces de stockage de sa variante (est_stockage, ou sa propre surface de stockage), déjà comptées dans la surface active par compute_storage_height().
La géométrie découpée est réaccrochée sur la grille de 5 cm et surface_m est recalculée.
Ces règles ne sont appliquées que si la géométrie ou l''objet parent (variante, surface de stockage) a changé.';



---- Change libelle of the permeability hypotheses
UPDATE desimper.nomenclature_hypotheses_permeabilite
SET libelle = 'Hypothèse favorable (1e-05 m/s)'
WHERE code = 'HF'
;
UPDATE desimper.nomenclature_hypotheses_permeabilite
SET libelle = 'Hypothèse moyenne (1e-06 m/s)'
WHERE code = 'HM'
;
UPDATE desimper.nomenclature_hypotheses_permeabilite
SET libelle = 'Hypothèse défavorable (3e-07 m/s)'
WHERE code = 'HD'
;