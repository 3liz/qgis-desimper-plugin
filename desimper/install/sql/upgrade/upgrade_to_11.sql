-- Rain method: the storage surface is always counted as an active surface, with a runoff coefficient of 1.
-- Consequence on the topology: a "bassin d'apport" cannot cover a storage surface of its variant anymore,
-- otherwise that surface would be counted twice. Its covering part is cut off, like for the other rules.
-- Existing data are not modified: the heights already computed are updated at the next computation.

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


-- FUNCTION aa_before_insert_or_update()
COMMENT ON FUNCTION desimper.aa_before_insert_or_update() IS 'Met automatiquement à jour les champs suivants : cree_le, modifie_le, geom, commune_principale, fk_id_secteur_hydrologique, surface_m.
Pour les surfaces et les bassins d''apport, applique aussi les règles de topologie :
- la partie de la géométrie en dehors du projet est découpée (erreur si la géométrie est entièrement en dehors) ;
- la partie de la géométrie qui recouvre d''autres objets du même type dans la même variante est découpée ; ces objets voisins ne sont pas modifiés (erreur s''il ne reste rien) ;
- un bassin d''apport est aussi découpé par les surfaces de stockage de sa variante (est_stockage, ou sa propre surface de stockage), déjà comptées dans la surface active par compute_storage_height().
La géométrie découpée est réaccrochée sur la grille de 5 cm et surface_m est recalculée.
Ces règles ne sont appliquées que si la géométrie ou l''objet parent (variante, surface de stockage) a changé.';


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

        -- Store the maximum height to store of the return period and the duration to reach it
        IF hauteur_max IS NOT NULL THEN
            INSERT INTO desimper.resultats_pluie_surface_stockage
                (fk_id_surface_stockage, periode_retour, hauteur_a_stocker, temps_pic)
            VALUES
                (id_surface_stockage, periode.periode_retour, round(hauteur_max, 2), duree_pic);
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


-- FUNCTION compute_storage_height(id_surface_stockage integer)
COMMENT ON FUNCTION desimper.compute_storage_height(id_surface_stockage integer) IS 'Calcule par la méthode des pluies, pour chaque période de retour du secteur hydrologique du projet, la hauteur maximale à stocker (mm) sur une surface de stockage, et la durée de pluie (min) pour l''atteindre, et les enregistre dans la table resultats_pluie_surface_stockage.
La surface active est la somme des surfaces actives de tous ses bassins d''apport (surface x coefficient de ruissellement), plus la surface de stockage elle-même avec un coefficient de 1.';

--
-- Update runoff coefficient for "Autres surfaces imperméables" & "Autres surfaces perméables"
--
UPDATE desimper.nomenclature_revetements
SET coef_ruissellement = 1
WHERE code IN ('ASI');

UPDATE desimper.nomenclature_revetements
SET coef_ruissellement = 0.5
WHERE code IN ('ASP');

-- Fix wrong impermeable values (they were inverted)
UPDATE desimper.nomenclature_revetements
SET impermeable = NOT impermeable;


-- Add documentation table
CREATE TABLE desimper.documentation (
    id integer NOT NULL,
    libelle text NOT NULL,
    description text,
    categorie text NOT NULL,
    document text,
    illustration text,
    lien text,
    cree_le timestamp without time zone DEFAULT (now())::timestamp(0) without time zone,
    modifie_le timestamp without time zone DEFAULT (now())::timestamp(0) without time zone,
    login text
);

COMMENT ON TABLE desimper.documentation IS 'Liste les items de documentation à présenter aux utilisateurs';
COMMENT ON COLUMN desimper.documentation.id IS 'Identifiant unique de l''item de documentation';
COMMENT ON COLUMN desimper.documentation.libelle IS 'Libellé (titre) de l''item, affiché aux utilisateurs';
COMMENT ON COLUMN desimper.documentation.description IS 'Description détaillée du contenu de l''item';
COMMENT ON COLUMN desimper.documentation.categorie IS 'Catégorie de l''item, utilisée pour regrouper la documentation';
COMMENT ON COLUMN desimper.documentation.document IS 'Chemin du document associé (fichier PDF, etc.)';
COMMENT ON COLUMN desimper.documentation.illustration IS 'Chemin de l''image d''illustration de l''item';
COMMENT ON COLUMN desimper.documentation.lien IS 'Lien (URL) vers une ressource externe';
COMMENT ON COLUMN desimper.documentation.cree_le IS 'Date et heure de création de l''item';
COMMENT ON COLUMN desimper.documentation.modifie_le IS 'Date et heure de dernière modification de l''item';
COMMENT ON COLUMN desimper.documentation.login IS 'Identifiant de l''utilisateur ayant créé ou modifié l''item en dernier';

ALTER TABLE desimper.documentation ALTER COLUMN id ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME desimper.documentation_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);

ALTER TABLE ONLY desimper.documentation
    ADD CONSTRAINT documentation_pkey PRIMARY KEY (id);

CREATE TRIGGER trg_aa_before_insert_or_update BEFORE INSERT OR UPDATE ON desimper.documentation FOR EACH ROW EXECUTE FUNCTION desimper.aa_before_insert_or_update();
