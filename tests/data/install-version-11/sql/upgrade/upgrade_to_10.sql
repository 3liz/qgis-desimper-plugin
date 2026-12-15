-- Avoid adding contexts smaller than 1 m² to the database
-- fill_contextes_projets(integer)
CREATE OR REPLACE FUNCTION desimper.fill_contextes_projets(id_projet integer) RETURNS json
    LANGUAGE plpgsql
    AS $_$
DECLARE 
    contexte record;
    geom_projet geometry;
    login_projet text;
BEGIN

    -- Check if id projet exist
    IF (SELECT COUNT(*) FROM desimper.projets WHERE id = id_projet) = 0 THEN
        RETURN json_build_object(
            'status', 'error',
            'message', 'Le projet passé en paramètre n''existe pas'
        );
    END IF;
    
    -- Get the geom and the login of the project
    SELECT ST_CollectionExtract(ST_MakeValid(geom), 3), login
    INTO geom_projet, login_projet
    FROM desimper.projets WHERE id = id_projet;

    -- Clear the table 
    DELETE FROM desimper.contextes_projets WHERE fk_id_projet = id_projet;

    -- Reset the sequence
    PERFORM setval(
        pg_get_serial_sequence('desimper.contextes_projets', 'id'),
        COALESCE((SELECT MAX(id) FROM desimper.contextes_projets), 0) + 1,
        false
    );   

    -- Loop to add all context who intersect the project
    FOR contexte IN SELECT nom_schema, nom_table, code, calcul_indicateur, calcul_contrainte, calcul_couleur
    FROM desimper.liste_contextes
    WHERE to_regclass(format('%I.%I', nom_schema, nom_table)) IS NOT NULL -- avoid errors when a context is listed in liste_contextes but its data has not been imported yet
    LOOP
        EXECUTE format(
            $SQL$
                INSERT INTO desimper.contextes_projets
                    (fk_id_projet, geom, code_contexte, id_objet_contexte, surface_m, login, indicateur, est_contrainte, couleur)
                SELECT
                    %1$L,
                    ST_Multi(ST_CollectionExtract(ST_MakeValid(valid_contexts.geom), 3)),
                    %2$L,
                    valid_contexts.id,
                    ST_Area(valid_contexts.geom),
                    %6$L,
                    (%7$s),
                    (%8$s),
                    (%9$s)
                FROM (
                    SELECT c.id AS id,
                    c.valeur AS valeur,
                    ST_Multi(ST_CollectionExtract(ST_Intersection(%3$L, ST_MakeValid(c.geom)), 3)) AS geom
                    FROM %4$I.%5$I AS c
                    WHERE ST_Intersects(c.geom, %3$L)
                ) AS valid_contexts
                WHERE NOT ST_IsEmpty(valid_contexts.geom) AND ST_Area(valid_contexts.geom) >= 1
            $SQL$,
            id_projet, contexte.code, geom_projet, contexte.nom_schema, contexte.nom_table, login_projet,
            COALESCE(contexte.calcul_indicateur, 'NULL'),
            COALESCE(contexte.calcul_contrainte, 'NULL'),
            COALESCE(contexte.calcul_couleur, 'NULL')
        );
    END LOOP;

    RETURN json_build_object(
            'status', 'success',
            'message', 'ok',
            'rows_inserted', (SELECT COUNT(*) FROM desimper.contextes_projets WHERE fk_id_projet = id_projet),
            'contexts_intersected', (SELECT COUNT(DISTINCT(code_contexte)) FROM desimper.contextes_projets WHERE fk_id_projet = id_projet)
    );

END;
$_$;


-- FUNCTION fill_contextes_projets(id_projet integer)
COMMENT ON FUNCTION desimper.fill_contextes_projets(id_projet integer) IS 'Ajoute à la table contextes_projets les contextes qui intersectent le projet';


-- Add topology rules for surfaces and "bassins d'apport"
-- 1. The part outside the project geometry is cut off (the geometry then follows the project edge).
--    An error is raised only if the whole geometry is outside the project.
-- 2. Surfaces of the same variant must not overlap each other:
--    the part of the edited surface covering other surfaces is cut off.
-- 3. "Bassins d'apport" of the same variant must not overlap each other:
--    the part of the edited "bassin d'apport" covering other ones is cut off.
--    For rules 2 and 3, an error is raised only if nothing remains after cutting.
-- These rules are added at the end of aa_before_insert_or_update(),
-- already fired before each insert or update on both tables.

-- aa_before_insert_or_update()
CREATE OR REPLACE FUNCTION desimper.aa_before_insert_or_update() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    newjsonb jsonb;
    -- Topology: label of the edited object, used in the error messages
    libelle_objet text;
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
        -- Rule 3: "bassins d'apport" of the same variant
        SELECT ST_Union(ba.geom) INTO geom_voisins
        FROM desimper.bassins_apport AS ba
        JOIN desimper.surfaces_projet AS s ON s.id = ba.fk_id_surface
        WHERE s.fk_id_variante = id_variante_objet
        AND ba.id IS DISTINCT FROM NEW.id
        AND ST_Intersects(ba.geom, geom_decoupee);
    END IF;

    -- geom_voisins is NULL when no neighbour intersects the object
    IF geom_voisins IS NOT NULL THEN
        geom_decoupee = ST_Multi(ST_CollectionExtract(ST_Difference(geom_decoupee, geom_voisins), 3));

        IF ST_IsEmpty(geom_decoupee) THEN
            RAISE EXCEPTION '% se trouve entièrement sous d''autres objets de la même variante.',
                libelle_objet;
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
- la partie de la géométrie qui recouvre d''autres objets du même type dans la même variante est découpée ; ces objets voisins ne sont pas modifiés (erreur s''il ne reste rien).
La géométrie découpée est réaccrochée sur la grille de 5 cm et surface_m est recalculée.
Ces règles ne sont appliquées que si la géométrie ou l''objet parent (variante, surface de stockage) a changé.';
