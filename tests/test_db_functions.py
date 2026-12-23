"""Tests the SQL functions of the database."""

from decimal import Decimal
from typing import Any

import psycopg
import pytest


def test_fill_contextes_projets(
    initialized_database: psycopg.Connection,
    imported_context: dict[str, Any],
):
    """Fill the contextes_projets table with the contexts intersecting a project."""
    assert imported_context["OUTPUT_STATUS"] == 1

    cursor = initialized_database.cursor()

    # Unknown project is rejected
    cursor.execute("SELECT desimper.fill_contextes_projets(-1)")
    record = cursor.fetchone()
    assert record is not None
    result = record[0]
    assert result["status"] == "error"
    assert result["message"] == "Le projet passé en paramètre n'existe pas"

    # The contexts intersecting the project are inserted
    cursor.execute("SELECT desimper.fill_contextes_projets(1)")
    record = cursor.fetchone()
    assert record is not None
    result = record[0]
    assert result["status"] == "success"
    assert result["contexts_intersected"] == 1
    assert result["rows_inserted"] > 0

    # The right contexts intersecting the project are inserted
    cursor.execute("""
        SELECT id, fk_id_projet, surface_m, code_contexte, id_objet_contexte
        FROM desimper.contextes_projets
        ORDER BY id
    """)
    assert cursor.fetchone() == (1, 1, Decimal("2500.00"), "BAI", 1)
    assert cursor.fetchone() == (2, 1, Decimal("10000.00"), "BAI", 4)

    # Running the function again does not duplicate the rows
    cursor.execute("SELECT desimper.fill_contextes_projets(1)")
    record = cursor.fetchone()
    assert record is not None
    assert record[0]["rows_inserted"] == 2

    # A project without any intersecting context inserts nothing
    cursor.execute("SELECT desimper.fill_contextes_projets(2)")
    record = cursor.fetchone()
    assert record is not None
    result = record[0]
    assert result["status"] == "success"
    assert result["rows_inserted"] == 0
    assert result["contexts_intersected"] == 0


# Synthetic hydrological data: a 500 x 500 m D8 raster at 1 m, from (-150, -150)
# to (350, 350), where every cell flows to the east (TauDEM code 1), split into
# 4 tiles, and a single elementary watershed covering the whole raster.
HYDRO_DATA_SQL = """
    INSERT INTO desimper.hydro_grille (x0, y0, sx, sy, srid, ncols)
    VALUES (-150, 350, 1, -1, 2154, 500);

    INSERT INTO desimper.raster_d8 (rast)
    SELECT ST_Tile(
        ST_AddBand(
            ST_MakeEmptyRaster(500, 500, -150, 350, 1, -1, 0, 0, 2154),
            '16BSI'::text, 1, -32768
        ),
        250, 250
    );

    INSERT INTO desimper.hydro_noeuds (id, piece, geom, precalc)
    VALUES (1, 1, ST_Multi(ST_MakeEnvelope(-150, -150, 350, 350, 2154)), false);
"""

HYDRO_TABLES = "desimper.hydro_grille, desimper.raster_d8, desimper.hydro_noeuds"


def load_hydro_data(cursor: psycopg.Cursor):
    """Load the synthetic hydrological data"""
    cursor.execute(HYDRO_DATA_SQL)


def test_bassins_versants(initialized_database: psycopg.Connection):
    """Compute, correct and invalidate the watersheds of a project."""
    cursor = initialized_database.cursor()

    def bassins_versants() -> list[tuple[int, bool]]:
        cursor.execute("""
            SELECT id, corrige
            FROM desimper.bassins_versants
            WHERE fk_id_projet = 1
            ORDER BY corrige
        """)
        return cursor.fetchall()

    def check_bassin_automatique(xmax: int, ymax: int):
        """Everything flows to the east: the automatic watershed of a project (0 0, xmax ymax)
        is the band of the project rows, from the west edge of the data to the project.
        The cells on the south and east edges of the project may be included by ST_Clip,
        as the project is aligned on the grid.
        """
        cursor.execute(
            """
            SELECT
                ST_Covers(geom, ST_MakeEnvelope(-150, 0, %(xmax)s, %(ymax)s, 2154)),
                ST_Covers(ST_MakeEnvelope(-150, -1, %(xmax)s + 1, %(ymax)s, 2154), geom)
            FROM desimper.bassins_versants
            WHERE fk_id_projet = 1 AND NOT corrige
            """,
            {"xmax": xmax, "ymax": ymax},
        )
        assert cursor.fetchone() == (True, True)

    # The hydrological data are not loaded
    with pytest.raises(psycopg.errors.RaiseException, match="ne sont pas chargées"):
        cursor.execute("SELECT desimper.calculer_bassin_versant(1)")

    # No automatic watershed to correct
    with pytest.raises(psycopg.errors.RaiseException, match="pas de bassin versant"):
        cursor.execute("SELECT desimper.creer_bassin_versant_corrige(1)")

    load_hydro_data(cursor)
    try:
        # Unknown project
        with pytest.raises(psycopg.errors.RaiseException, match="n'existe pas"):
            cursor.execute("SELECT desimper.calculer_bassin_versant(-1)")

        # The automatic watershed is created
        cursor.execute("SELECT desimper.calculer_bassin_versant(1)")
        record = cursor.fetchone()
        assert record is not None
        result = record[0]
        assert result["type"] == "FeatureCollection"
        assert result["features"][0]["geometry"]["type"] == "MultiPolygon"
        auto = bassins_versants()
        assert len(auto) == 1
        assert auto[0][1] is False

        check_bassin_automatique(100, 100)

        # Computing again updates the same row
        cursor.execute("SELECT desimper.calculer_bassin_versant(1)")
        assert bassins_versants() == auto

        # The corrected watershed is a copy of the automatic one
        cursor.execute("SELECT desimper.creer_bassin_versant_corrige(1)")
        record = cursor.fetchone()
        assert record is not None
        corrected_id = record[0]
        assert bassins_versants() == [auto[0], (corrected_id, True)]
        cursor.execute("""
            SELECT ST_Equals(a.geom, c.geom)
            FROM desimper.bassins_versants AS a, desimper.bassins_versants AS c
            WHERE a.fk_id_projet = 1 AND NOT a.corrige
            AND c.fk_id_projet = 1 AND c.corrige
        """)
        assert cursor.fetchone() == (True,)

        # Creating it again returns the existing one
        cursor.execute("SELECT desimper.creer_bassin_versant_corrige(1)")
        assert cursor.fetchone() == (corrected_id,)

        # Changing the project geometry removes the automatic watershed only
        cursor.execute("""
            UPDATE desimper.projets
            SET geom = ST_Multi(ST_GeomFromText('POLYGON((0 0, 0 200, 200 200, 200 0, 0 0))', 2154))
            WHERE id = 1
        """)
        assert bassins_versants() == [(corrected_id, True)]

        # Recomputing does not touch the corrected watershed
        cursor.execute("SELECT desimper.calculer_bassin_versant(1)")
        result = bassins_versants()
        assert len(result) == 2
        assert result[1] == (corrected_id, True)
        check_bassin_automatique(200, 200)

        # Deleting the project deletes its watersheds
        cursor.execute("DELETE FROM desimper.projets WHERE id = 1")
        assert bassins_versants() == []
    finally:
        cursor.execute(f"TRUNCATE {HYDRO_TABLES}")


def test_ecoulements(initialized_database: psycopg.Connection):
    """Compute and invalidate the flow arrows and flow lines of a project."""
    cursor = initialized_database.cursor()

    def counts() -> tuple[int, int]:
        cursor.execute("""
            SELECT
                (SELECT count(*) FROM desimper.fleches_ecoulement WHERE fk_id_projet = 1),
                (SELECT count(*) FROM desimper.lignes_ecoulement WHERE fk_id_projet = 1)
        """)
        record = cursor.fetchone()
        assert record is not None
        return record

    # The hydrological data are not loaded
    with pytest.raises(psycopg.errors.RaiseException, match="ne sont pas chargées"):
        cursor.execute("SELECT desimper.calculer_ecoulements(1)")

    load_hydro_data(cursor)
    try:
        # Unknown project
        with pytest.raises(psycopg.errors.RaiseException, match="n'existe pas"):
            cursor.execute("SELECT desimper.calculer_ecoulements(-1)")

        # Project (0 0, 100 100): 20 x 20 meshes of 5 m, 10 x 10 starting points every 10 m
        cursor.execute("SELECT desimper.calculer_ecoulements(1, 5, 10, 50)")
        record = cursor.fetchone()
        assert record is not None
        assert record[0] == {"fk_id_projet": 1, "nb_fleches": 400, "nb_lignes": 100}
        assert counts() == (400, 100)

        # Every arrow points to the east, with fully consistent directions
        cursor.execute("""
            SELECT min(angle), max(angle), min(coherence), max(coherence), min(nb_cellules)
            FROM desimper.fleches_ecoulement
            WHERE fk_id_projet = 1
        """)
        assert cursor.fetchone() == (90, 90, 1, 1, 25)

        # Every line goes east, until it leaves the project buffered by 50 m
        cursor.execute("""
            SELECT
                bool_and(ST_YMin(geom) = ST_YMax(geom)),
                min(ST_XMax(geom)), max(ST_XMax(geom)),
                min(longueur), max(longueur)
            FROM desimper.lignes_ecoulement
            WHERE fk_id_projet = 1
        """)
        assert cursor.fetchone() == (True, 150.5, 150.5, 60, 150)

        # Computing again replaces the previous computation
        cursor.execute("SELECT desimper.calculer_ecoulements(1, 5, 10, 50)")
        assert counts() == (400, 100)

        # Changing the project geometry removes the flows
        cursor.execute("""
            UPDATE desimper.projets
            SET geom = ST_Multi(ST_GeomFromText('POLYGON((0 0, 0 200, 200 200, 200 0, 0 0))', 2154))
            WHERE id = 1
        """)
        assert counts() == (0, 0)

        # Deleting the project deletes its flows
        cursor.execute("SELECT desimper.calculer_ecoulements(1)")
        assert counts() == (1600, 400)
        cursor.execute("DELETE FROM desimper.projets WHERE id = 1")
        assert counts() == (0, 0)
    finally:
        cursor.execute(f"TRUNCATE {HYDRO_TABLES}")


# Storage surfaces and variants: rain method, duplication and permeability choice.
#
# Input data built by creer_variante_avec_stockage(), to check the expected results by hand:
#
# - hydrological sector "CT1", Montana coefficients for a return period of 10 years:
#     from 6 to 60 min:    a = 17.028, b = 0.7222
#     from 60 to 360 min:  a = 17.14,  b = 0.7238
#     from 360 to 1440 min (extended up to 2880 min by compute_storage_height): a = 17.344, b = 0.7257
# - permeability K = 1e-6 m/s (hypothesis "HM") = 1e-6 x 1000 x 3600 = 3.6 mm/h
# - storage surface Sp = 15 m x 10 m = 150 m²
# - one "bassin d'apport" covering an asphalt surface ("EN", runoff coefficient 1) of 30 m x 10 m = 300 m²
#     -> active surface A = 300 x 1 + 150 x 1 (rain falling on the storage surface itself) = 450 m²
#     -> concentration coefficient Cc = A / Sp = 450 / 150 = 3
#
# Formulas of compute_storage_height(), for every minute t from 1 to 2880:
#     height to store  H(t) = a x t^(1 - b) x Cc - K x t / 60     (mm, K in mm/h)
#     H max = maximum of H(t), temps_pic = the minute t of H max
#     drain time = H max / K                                     (hours, K in mm/h)

# Expected result of the rain method for the input data above, for T = 10 years:
# (periode_retour, hauteur_a_stocker, temps_pic, coef_concentration, temps_vidange)
# - H max = 298.7021 mm, reached at t = 1882 min (range 360-1440 min: a = 17.344, b = 0.7257),
#   stored rounded to 2 decimals;
# - Cc = 3, stored rounded to 2 decimals;
# - drain time = 298.7021 / 3.6 = 82.97 h, stored as 83 (the column temps_vidange is an integer).
RESULTAT_ATTENDU = (10, Decimal("298.70"), 1882, Decimal("3.00"), 83)


def fetch_one(cursor: psycopg.Cursor) -> tuple[Any, ...]:
    """Return the single row of the last query (fails if there is none)."""
    record = cursor.fetchone()
    assert record is not None
    return record


def creer_variante_avec_stockage(cursor: psycopg.Cursor) -> dict[str, int]:
    """Create, in the project 1 of the test data, a variant with a storage surface
    and one "bassin d'apport": see the input data in the docstring of the module.

    The triggers compute the active surfaces and the results of the rain method
    as soon as the "bassin d'apport" is inserted.

    Return the ids of the created objects.
    """
    # Hydrological sector covering the project 1 (square 0 0 - 100 100), with its Montana coefficients
    cursor.execute("""
        INSERT INTO desimper.secteurs_hydrologiques (code, libelle, geom)
        VALUES ('CT1', 'Secteur de test', ST_Multi(ST_MakeEnvelope(-1000, -1000, 1000, 1000, 2154)))
        RETURNING id
    """)
    (id_secteur,) = fetch_one(cursor)

    cursor.execute(
        """
        INSERT INTO desimper.nomenclature_montana
            (fk_id_secteur_hydrologique, periode_retour, debut_duree_pluie, fin_duree_pluie, a, b)
        VALUES
            (%(secteur)s, 10, 6, 60, 17.028, 0.7222),
            (%(secteur)s, 10, 60, 360, 17.14, 0.7238),
            (%(secteur)s, 10, 360, 1440, 17.344, 0.7257)
        """,
        {"secteur": id_secteur},
    )

    # The trigger only sets the sector of a project when its geometry changes: set it directly
    cursor.execute(
        "UPDATE desimper.projets SET fk_id_secteur_hydrologique = %s WHERE id = 1",
        (id_secteur,),
    )

    # Variant with the hypothesis "HM": the trigger sets permeabilite to 1e-6 m/s
    cursor.execute("""
        INSERT INTO desimper.variantes (fk_id_projet, libelle, etat_initial, hypothese_permeabilite)
        VALUES (1, 'Variante de test', true, 'HM')
        RETURNING id
    """)
    (id_variante,) = fetch_one(cursor)

    # Coordinates on the 5 cm grid, so that the triggers do not modify the geometries.
    # surface_m is computed by the trigger from the geometry.
    # Storage surface: 15 x 10 = 150 m²
    cursor.execute(
        """
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage)
        VALUES
            (1, %s, 0, ST_Multi(ST_MakeEnvelope(0, 0, 15, 10, 2154)), 'PLA', 'EV', true)
        RETURNING id
        """,
        (id_variante,),
    )
    (id_stockage,) = fetch_one(cursor)

    # Asphalt surface next to it: 30 x 10 = 300 m², runoff coefficient 1
    cursor.execute(
        """
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage)
        VALUES
            (1, %s, 0, ST_Multi(ST_MakeEnvelope(15, 0, 45, 10, 2154)), 'CHA', 'EN', false)
        RETURNING id
        """,
        (id_variante,),
    )
    (id_enrobe,) = fetch_one(cursor)

    # "Bassin d'apport" of the storage surface, covering exactly the asphalt surface
    cursor.execute(
        """
        INSERT INTO desimper.bassins_apport (fk_id_surface, geom)
        VALUES (%s, ST_Multi(ST_MakeEnvelope(15, 0, 45, 10, 2154)))
        RETURNING id
        """,
        (id_stockage,),
    )
    (id_bassin,) = fetch_one(cursor)

    return {
        "variante": id_variante,
        "stockage": id_stockage,
        "enrobe": id_enrobe,
        "bassin": id_bassin,
    }


def resultats_pluie(cursor: psycopg.Cursor, id_stockage: int) -> list[tuple[Any, ...]]:
    """Return the results of the rain method of a storage surface, by return period."""
    cursor.execute(
        """
        SELECT periode_retour, hauteur_a_stocker, temps_pic, coef_concentration, temps_vidange
        FROM desimper.resultats_pluie_surface_stockage
        WHERE fk_id_surface_stockage = %s
        ORDER BY periode_retour
        """,
        (id_stockage,),
    )
    return cursor.fetchall()


def permeabilite_variante(cursor: psycopg.Cursor, id_variante: int) -> tuple[Any, ...]:
    """Return (hypothese_permeabilite, permeabilite_utilisateur, permeabilite) of a variant."""
    cursor.execute(
        """
        SELECT hypothese_permeabilite, permeabilite_utilisateur, permeabilite
        FROM desimper.variantes
        WHERE id = %s
        """,
        (id_variante,),
    )
    return fetch_one(cursor)


def test_compute_storage_height(initialized_database: psycopg.Connection):
    """Compute the height to store, the concentration coefficient and the drain time
    of a storage surface (rain method)."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)

    # The active surfaces of the "bassin d'apport": only the asphalt surface (300 m²).
    # The storage surface only touches the "bassin d'apport" by an edge: no area in common.
    cursor.execute(
        """
        SELECT fk_id_surface, surface_m
        FROM desimper.surfaces_actives
        WHERE fk_id_bassin_apport = %s
        AND surface_m > 0
        """,
        (ids["bassin"],),
    )
    assert cursor.fetchall() == [(ids["enrobe"], Decimal("300.00"))]

    # The results have been computed by the triggers when the "bassin d'apport" was inserted
    assert resultats_pluie(cursor, ids["stockage"]) == [RESULTAT_ATTENDU]

    # Calling the function again gives the same results (they are replaced, not added)
    cursor.execute("SELECT desimper.compute_storage_height(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "success"
    assert resultats_pluie(cursor, ids["stockage"]) == [RESULTAT_ATTENDU]

    # Variant without permeability: error, and the outdated results are removed
    cursor.execute(
        """
        UPDATE desimper.variantes
        SET hypothese_permeabilite = NULL, permeabilite = NULL
        WHERE id = %s
        """,
        (ids["variante"],),
    )
    cursor.execute("SELECT desimper.compute_storage_height(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "error"
    assert "pas de perméabilité" in retour["message"]
    assert resultats_pluie(cursor, ids["stockage"]) == []


def test_dupliquer_variante(initialized_database: psycopg.Connection):
    """Duplicate a variant with its surfaces and its "bassins d'apport"."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)

    cursor.execute(
        "SELECT desimper.dupliquer_variante(%s, %s, %s)",
        (ids["variante"], "Copie", "test"),
    )
    (id_copie,) = fetch_one(cursor)
    assert id_copie != ids["variante"]

    # The copy is in the same project, is not the initial state, and keeps the permeability choice
    cursor.execute(
        """
        SELECT fk_id_projet, libelle, etat_initial, login, hypothese_permeabilite, permeabilite
        FROM desimper.variantes
        WHERE id = %s
        """,
        (id_copie,),
    )
    assert fetch_one(cursor) == (1, "Copie", False, "test", "HM", Decimal("0.000001"))

    # The 2 surfaces are copied: same geometry, coating and storage flag as a source surface
    cursor.execute(
        """
        SELECT
            count(*),
            count(*) FILTER (
                WHERE EXISTS (
                    SELECT 1
                    FROM desimper.surfaces_projet AS source
                    WHERE source.fk_id_variante = %(source)s
                    AND ST_Equals(source.geom, copie.geom)
                    AND source.fk_revetements = copie.fk_revetements
                    AND source.est_stockage = copie.est_stockage
                )
            )
        FROM desimper.surfaces_projet AS copie
        WHERE copie.fk_id_variante = %(copie)s
        """,
        {"source": ids["variante"], "copie": id_copie},
    )
    assert fetch_one(cursor) == (2, 2)

    # The "bassin d'apport" is copied, and attached to the copy of the storage surface
    cursor.execute(
        """
        SELECT
            stockage_copie.id,
            ST_Equals(bassin_copie.geom, bassin_source.geom)
        FROM desimper.bassins_apport AS bassin_copie
        JOIN desimper.surfaces_projet AS stockage_copie ON stockage_copie.id = bassin_copie.fk_id_surface
        JOIN desimper.bassins_apport AS bassin_source ON bassin_source.id = %(bassin)s
        WHERE stockage_copie.fk_id_variante = %(copie)s
        """,
        {"bassin": ids["bassin"], "copie": id_copie},
    )
    bassins_copies = cursor.fetchall()
    assert len(bassins_copies) == 1
    id_stockage_copie, meme_geometrie = bassins_copies[0]
    assert id_stockage_copie != ids["stockage"]
    assert meme_geometrie is True

    # The results of the copy are computed again by the triggers: same values as the source
    assert resultats_pluie(cursor, id_stockage_copie) == [RESULTAT_ATTENDU]

    # The source variant is unchanged
    assert resultats_pluie(cursor, ids["stockage"]) == [RESULTAT_ATTENDU]
    cursor.execute(
        "SELECT count(*) FROM desimper.surfaces_projet WHERE fk_id_variante = %s",
        (ids["variante"],),
    )
    assert fetch_one(cursor) == (2,)

    # The label of the copy is mandatory (an empty label or a label made of spaces is refused)
    for libelle in ("", "   ", None):
        with pytest.raises(psycopg.errors.RaiseException, match="ne peut pas être vide"):
            cursor.execute(
                "SELECT desimper.dupliquer_variante(%s, %s, %s)",
                (ids["variante"], libelle, "test"),
            )

    # Unknown variant
    with pytest.raises(psycopg.errors.RaiseException, match="n'existe pas"):
        cursor.execute("SELECT desimper.dupliquer_variante(-1, 'Copie', 'test')")


def coef_concentration(cursor: psycopg.Cursor, id_stockage: int) -> list[Any]:
    """Return the concentration coefficient of the results of a storage surface
    (empty list without result)."""
    return [resultat[3] for resultat in resultats_pluie(cursor, id_stockage)]


def test_bassins_apport_externes(initialized_database: psycopg.Connection):
    """Add the active surface of the "bassins d'apport externes" to the rain method."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)
    hauteur_sans_externe = RESULTAT_ATTENDU[1]

    # External "bassin d'apport" in asphalt ("EN", runoff coefficient 1), drawn from x = 90 to 115:
    # it straddles the edge of the project (square 0 0 - 100 100).
    # The trigger cuts off the part inside the project: 15 m x 10 m = 150 m² are left (from x = 100),
    # and surface_m is computed on the cut geometry.
    cursor.execute(
        """
        INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom)
        VALUES (%s, 'EN', ST_Multi(ST_MakeEnvelope(90, 0, 115, 10, 2154)))
        RETURNING id, surface_m, ST_Equals(geom, ST_MakeEnvelope(100, 0, 115, 10, 2154))
        """,
        (ids["stockage"],),
    )
    id_externe, surface_externe, decoupe_par_projet = fetch_one(cursor)
    assert surface_externe == Decimal("150.00")
    assert decoupe_par_projet is True

    # An external "bassin d'apport" entirely inside the project is refused
    with pytest.raises(psycopg.errors.RaiseException, match="entièrement à l'intérieur de son projet"):
        cursor.execute(
            """
            INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom)
            VALUES (%s, 'EN', ST_Multi(ST_MakeEnvelope(50, 50, 60, 60, 2154)))
            """,
            (ids["stockage"],),
        )

    # A second external "bassin d'apport" drawn from x = 110 to 125 overlaps the first one (x = 100 to 115):
    # the overlapping part is cut off, 10 m x 10 m = 100 m² are left (from x = 115).
    # The first one is not modified.
    cursor.execute(
        """
        INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom)
        VALUES (%s, 'EN', ST_Multi(ST_MakeEnvelope(110, 0, 125, 10, 2154)))
        RETURNING id, surface_m, ST_Equals(geom, ST_MakeEnvelope(115, 0, 125, 10, 2154))
        """,
        (ids["stockage"],),
    )
    id_second, surface_second, decoupe_par_voisin = fetch_one(cursor)
    assert surface_second == Decimal("100.00")
    assert decoupe_par_voisin is True
    cursor.execute("SELECT surface_m FROM desimper.bassins_apport_externes WHERE id = %s", (id_externe,))
    assert fetch_one(cursor) == (Decimal("150.00"),)

    # An external "bassin d'apport" entirely covered by the others is refused
    message_recouvert = "entièrement sous d'autres bassins d'apport externes"
    with pytest.raises(psycopg.errors.RaiseException, match=message_recouvert):
        cursor.execute(
            """
            INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom)
            VALUES (%s, 'EN', ST_Multi(ST_MakeEnvelope(105, 0, 120, 10, 2154)))
            """,
            (ids["stockage"],),
        )

    # Remove the second one, to check the results with the first one only below
    cursor.execute("DELETE FROM desimper.bassins_apport_externes WHERE id = %s", (id_second,))

    # Recomputed by the trigger: A = 300 (bassin d'apport) + 150 x 1 (external) + 150 (storage) = 600 m²,
    # Cc = 600 / 150 = 4, and more water to store than without the external "bassin d'apport"
    assert coef_concentration(cursor, ids["stockage"]) == [Decimal("4.00")]
    assert resultats_pluie(cursor, ids["stockage"])[0][1] > hauteur_sans_externe

    # Change of coating, to green spaces ("EV", runoff coefficient 0.2):
    # A = 300 + 150 x 0.2 + 150 = 480 m², Cc = 480 / 150 = 3.2
    cursor.execute(
        "UPDATE desimper.bassins_apport_externes SET fk_revetements = 'EV' WHERE id = %s",
        (id_externe,),
    )
    assert coef_concentration(cursor, ids["stockage"]) == [Decimal("3.20")]

    # The duplication of the variant copies the external "bassin d'apport", attached to the copy
    # of the storage surface, with the same coating: same results as the source
    cursor.execute(
        "SELECT desimper.dupliquer_variante(%s, %s, %s)",
        (ids["variante"], "Copie", "test"),
    )
    (id_copie,) = fetch_one(cursor)
    cursor.execute(
        """
        SELECT bae.fk_id_surface, bae.fk_revetements, bae.surface_m
        FROM desimper.bassins_apport_externes AS bae
        JOIN desimper.surfaces_projet AS stockage ON stockage.id = bae.fk_id_surface
        WHERE stockage.fk_id_variante = %s
        """,
        (id_copie,),
    )
    externes_copies = cursor.fetchall()
    assert len(externes_copies) == 1
    id_stockage_copie, revetement_copie, surface_copie = externes_copies[0]
    assert id_stockage_copie != ids["stockage"]
    assert (revetement_copie, surface_copie) == ("EV", Decimal("150.00"))
    assert coef_concentration(cursor, id_stockage_copie) == [Decimal("3.20")]

    # Without its "bassin d'apport", the storage surface is still computed with its external one:
    # A = 150 x 0.2 + 150 = 180 m², Cc = 180 / 150 = 1.2
    cursor.execute("DELETE FROM desimper.bassins_apport WHERE id = %s", (ids["bassin"],))
    assert coef_concentration(cursor, ids["stockage"]) == [Decimal("1.20")]

    # Without any "bassin d'apport" left: no result
    cursor.execute("DELETE FROM desimper.bassins_apport_externes WHERE id = %s", (id_externe,))
    assert resultats_pluie(cursor, ids["stockage"]) == []
    cursor.execute("SELECT desimper.compute_storage_height(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "error"
    assert "pas de bassin d'apport" in retour["message"]

    # Deleting a storage surface deletes its external "bassins d'apport" (ON DELETE CASCADE)
    cursor.execute("DELETE FROM desimper.surfaces_projet WHERE id = %s", (id_stockage_copie,))
    cursor.execute(
        "SELECT count(*) FROM desimper.bassins_apport_externes WHERE fk_id_surface = %s",
        (id_stockage_copie,),
    )
    assert fetch_one(cursor) == (0,)


def test_variante_etat_initial(initialized_database: psycopg.Connection):
    """The initial-state variant of a project is always called "État initial"."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)

    def libelle_et_etat_initial(id_variante: int) -> tuple:
        """Label and initial-state flag of a variant."""
        cursor.execute(
            "SELECT libelle, etat_initial FROM desimper.variantes WHERE id = %s",
            (id_variante,),
        )
        return fetch_one(cursor)

    def renommer(id_variante: int, libelle: str):
        """Try to rename a variant."""
        cursor.execute(
            "UPDATE desimper.variantes SET libelle = %s WHERE id = %s",
            (libelle, id_variante),
        )

    # The first variant of the project is its initial state: the label it was created with is replaced
    assert libelle_et_etat_initial(ids["variante"]) == ("État initial", True)

    # It cannot be renamed
    renommer(ids["variante"], "Autre nom")
    assert libelle_et_etat_initial(ids["variante"]) == ("État initial", True)

    # Another variant of the project keeps the label given by the user, and can be renamed
    cursor.execute("""
        INSERT INTO desimper.variantes (fk_id_projet, libelle, etat_initial, hypothese_permeabilite)
        VALUES (1, 'Variante 2', true, 'HM')
        RETURNING id
    """)
    (id_variante_2,) = fetch_one(cursor)
    assert libelle_et_etat_initial(id_variante_2) == ("Variante 2", False)

    renommer(id_variante_2, "Variante 2 bis")
    assert libelle_et_etat_initial(id_variante_2) == ("Variante 2 bis", False)


def test_permeabilite_variante(initialized_database: psycopg.Connection):
    """Deduce the permeability of a variant from the choice of the user."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)
    id_variante = ids["variante"]

    def choisir(hypothese: str | None, valeur: str | None = None):
        """Set the permeability choice of the variant, and the entered value."""
        cursor.execute(
            """
            UPDATE desimper.variantes
            SET hypothese_permeabilite = %s, permeabilite_utilisateur = %s::numeric
            WHERE id = %s
            """,
            (hypothese, valeur, id_variante),
        )

    def hauteur_a_stocker() -> Decimal:
        """Height to store of the storage surface, for T = 10 years."""
        return resultats_pluie(cursor, ids["stockage"])[0][1]

    # Hypothesis "HM": value of the nomenclature
    assert permeabilite_variante(cursor, id_variante) == ("HM", None, Decimal("0.000001"))
    hauteur_hm = hauteur_a_stocker()

    # Hypothesis "HF": more permeable soil, so the results are computed again with a lower height
    choisir("HF")
    assert permeabilite_variante(cursor, id_variante) == ("HF", None, Decimal("0.00001"))
    assert hauteur_a_stocker() < hauteur_hm

    # "AUTRE": the value entered by the user is copied into permeabilite
    choisir("AUTRE", "0.000005")
    assert permeabilite_variante(cursor, id_variante) == ("AUTRE", Decimal("0.000005"), Decimal("0.000005"))

    # Back to a hypothesis while the entered value is still set (as sent by the hidden form field):
    # the entered value is cleared
    cursor.execute(
        "UPDATE desimper.variantes SET hypothese_permeabilite = 'HD' WHERE id = %s",
        (id_variante,),
    )
    assert permeabilite_variante(cursor, id_variante) == ("HD", None, Decimal("0.0000003"))

    # No choice: the permeability sent is kept
    cursor.execute(
        """
        UPDATE desimper.variantes
        SET hypothese_permeabilite = NULL, permeabilite = 0.00002
        WHERE id = %s
        """,
        (id_variante,),
    )
    assert permeabilite_variante(cursor, id_variante) == (None, None, Decimal("0.00002"))

    # "AUTRE" without entered value
    with pytest.raises(psycopg.errors.CheckViolation, match="variantes_permeabilite_utilisateur_autre_check"):
        choisir("AUTRE")

    # Entered value out of the bounds: strictly between 0 and 1 m/s
    for valeur in ("1.5", "0"):
        with pytest.raises(psycopg.errors.CheckViolation, match="variantes_permeabilite_utilisateur_check"):
            choisir("AUTRE", valeur)

    # Unknown hypothesis code
    with pytest.raises(psycopg.errors.ForeignKeyViolation, match="fk_hypothese_permeabilite"):
        choisir("XX")

    # The refused updates have not changed the variant
    assert permeabilite_variante(cursor, id_variante) == (None, None, Decimal("0.00002"))


# Vigilance points of the storage surfaces.
#
# Synthetic DEM: a 200 x 200 m raster at 1 m, from (-50, -50) to (150, 150), covering
# the project 1 (square 0 0 - 100 100). It is an inclined plane rising to the east:
# the altitude of a pixel is (column number x pente / 100), so that its slope is
# exactly `pente` %. It is split into tiles of 55 pixels: a tile limit (x = 5) crosses
# the storage surface of creer_variante_avec_stockage() (0 0 - 15 10).
MNT_SQL = """
    INSERT INTO desimper.raster_mnt (rast)
    SELECT ST_Tile(
        ST_MapAlgebra(
            ST_AddBand(
                ST_MakeEmptyRaster(200, 200, -50, 150, 1, -1, 0, 0, 2154),
                '32BF'::text, 0
            ),
            1, '32BF', %(expression)s
        ),
        55, 55
    )
"""


def charger_mnt_expression(cursor: psycopg.Cursor, expression: str):
    """Replace the DEM by a raster whose altitudes (m) are given by a map algebra expression.

    [rast.x] is the column number and [rast.y] the row number of the pixel, from 1.
    With 1 m pixels from (-50, 150), the pixel (x, y) has its centre at (x - 50.5, 150.5 - y):
    the storage surface (0 0 - 15 10) covers the columns 51 to 65 and the rows 141 to 150.
    """
    cursor.execute("DELETE FROM desimper.raster_mnt")
    cursor.execute(MNT_SQL, {"expression": expression})


def charger_mnt(cursor: psycopg.Cursor, pente: float):
    """Replace the DEM by an inclined plane whose slope is `pente` %."""
    # Altitude (m) = column number (1 m pixels) x slope / 100
    charger_mnt_expression(cursor, f"[rast.x] * {pente / 100}")


def points_vigilance(cursor: psycopg.Cursor, id_surface: int) -> list[tuple[Any, ...]]:
    """Return (code, valeur, point inside the surface, variant) of the vigilance points of a surface.

    The variant (fk_id_variante) is copied from the surface: Lizmap filters the points with it.
    """
    cursor.execute(
        """
        SELECT v.fk_vigilance, v.valeur, ST_Within(v.geom, sp.geom), v.fk_id_variante
        FROM desimper.vigilance AS v
        JOIN desimper.surfaces_projet AS sp ON sp.id = v.fk_id_surface
        WHERE v.fk_id_surface = %s
        ORDER BY v.fk_vigilance
        """,
        (id_surface,),
    )
    return cursor.fetchall()


def test_hydro_pente(initialized_database: psycopg.Connection):
    """Compute the slope under a polygon from the DEM (90th percentile of the pixel slopes)."""
    cursor = initialized_database.cursor()
    stockage = "ST_MakeEnvelope(0, 0, 15, 10, 2154)"
    # Schema and table of the DEM, passed to hydro_pente()
    mnt = "'desimper', 'raster_mnt'"

    # No DEM: no slope
    cursor.execute(f"SELECT desimper.hydro_pente({stockage}, {mnt})")
    assert fetch_one(cursor) == (None,)

    # Inclined planes: the slope is the same everywhere, even across the tile limit
    for pente in (0, 3, 8):
        charger_mnt(cursor, pente)
        cursor.execute(f"SELECT desimper.hydro_pente({stockage}, {mnt})")
        (resultat,) = fetch_one(cursor)
        assert resultat == pytest.approx(pente, abs=0.01)

    # Polygon smaller than a pixel: slope of the pixel under it
    cursor.execute(f"SELECT desimper.hydro_pente(ST_MakeEnvelope(1.1, 1.1, 1.4, 1.4, 2154), {mnt})")
    (resultat,) = fetch_one(cursor)
    assert resultat == pytest.approx(8, abs=0.01)

    # Polygon outside the DEM
    cursor.execute(f"SELECT desimper.hydro_pente(ST_MakeEnvelope(1000, 1000, 1010, 1010, 2154), {mnt})")
    assert fetch_one(cursor) == (None,)

    # Flat western half (columns 51 to 57), 10 % slope on the eastern half (columns 59 to 65),
    # 5 % on the column 58 in between. The mean would be about 5 %: the 90th percentile
    # gives the slope of the steep half, which is the problem for a storage surface.
    charger_mnt_expression(cursor, "GREATEST([rast.x] - 58, 0) * 0.1")
    cursor.execute(f"SELECT desimper.hydro_pente({stockage}, {mnt})")
    (resultat,) = fetch_one(cursor)
    assert resultat == pytest.approx(10, abs=0.01)

    # Flat ground with a single pixel raised by 1 m in the middle of the polygon (a low wall,
    # a kerb...): only its 8 neighbours are steep, about 5 % of the 150 pixels of the polygon.
    # The 90th percentile ignores them, the maximum (p_centile = 1) does not.
    charger_mnt_expression(cursor, "CASE WHEN [rast.x] = 58 AND [rast.y] = 145 THEN 1 ELSE 0 END")
    cursor.execute(f"SELECT desimper.hydro_pente({stockage}, {mnt})")
    (resultat,) = fetch_one(cursor)
    assert resultat == pytest.approx(0, abs=0.01)
    cursor.execute(f"SELECT desimper.hydro_pente({stockage}, {mnt}, 1)")
    (resultat,) = fetch_one(cursor)
    assert resultat > 5


def test_vigilance_pente(initialized_database: psycopg.Connection):
    """Compute the slope vigilance points of a storage surface."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)
    # Variant expected in the vigilance points of the surfaces
    variante = ids["variante"]

    # No DEM: no point, and no error
    assert points_vigilance(cursor, ids["stockage"]) == []
    cursor.execute("SELECT desimper.calculer_vigilance_pente(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "success"
    assert retour["message"] == "Pas de MNT sous la surface de stockage"

    # Slope between 2 and 5 %
    charger_mnt(cursor, 3)
    cursor.execute("SELECT desimper.calculer_vigilance_pente(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["code_vigilance"] == "PENTE_2_5"
    assert points_vigilance(cursor, ids["stockage"]) == [("PENTE_2_5", Decimal("3.00"), True, variante)]

    # Slope above 5 %: the previous point is replaced
    charger_mnt(cursor, 8)
    cursor.execute("SELECT desimper.calculer_vigilance_pente(%s)", (ids["stockage"],))
    assert points_vigilance(cursor, ids["stockage"]) == [("PENTE_SUP_5", Decimal("8.00"), True, variante)]

    # The surface which is not a storage surface: no point (trigger)
    cursor.execute(
        "UPDATE desimper.surfaces_projet SET est_stockage = false WHERE id = %s",
        (ids["stockage"],),
    )
    assert points_vigilance(cursor, ids["stockage"]) == []

    # Again a storage surface: the point is computed by the trigger
    cursor.execute(
        "UPDATE desimper.surfaces_projet SET est_stockage = true WHERE id = %s",
        (ids["stockage"],),
    )
    assert points_vigilance(cursor, ids["stockage"]) == [("PENTE_SUP_5", Decimal("8.00"), True, variante)]

    # The asphalt surface is not a storage surface: no point
    cursor.execute("SELECT desimper.calculer_vigilance_pente(%s)", (ids["enrobe"],))
    assert points_vigilance(cursor, ids["enrobe"]) == []

    # Half of the surface flat, half at 10 %: point PENTE_SUP_5
    # (the mean, about 5 %, would only have given PENTE_2_5)
    charger_mnt_expression(cursor, "GREATEST([rast.x] - 58, 0) * 0.1")
    cursor.execute("SELECT desimper.calculer_vigilance_pente(%s)", (ids["stockage"],))
    assert points_vigilance(cursor, ids["stockage"]) == [("PENTE_SUP_5", Decimal("10.00"), True, variante)]

    # Flat ground: no point
    charger_mnt(cursor, 0)
    cursor.execute("SELECT desimper.calculer_vigilance_pente(%s)", (ids["stockage"],))
    assert points_vigilance(cursor, ids["stockage"]) == []

    # A new storage surface gets its point when it is inserted (trigger)
    charger_mnt(cursor, 4)
    cursor.execute(
        """
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage)
        VALUES
            (1, %s, 0, ST_Multi(ST_MakeEnvelope(0, 50, 20, 60, 2154)), 'PLA', 'EV', true)
        RETURNING id
        """,
        (ids["variante"],),
    )
    (id_nouveau_stockage,) = fetch_one(cursor)
    assert points_vigilance(cursor, id_nouveau_stockage) == [("PENTE_2_5", Decimal("4.00"), True, variante)]

    # Deleting the surface deletes its points
    cursor.execute("DELETE FROM desimper.surfaces_projet WHERE id = %s", (id_nouveau_stockage,))
    cursor.execute("SELECT count(*) FROM desimper.vigilance WHERE fk_id_surface = %s", (id_nouveau_stockage,))
    assert fetch_one(cursor) == (0,)

    # Unknown surface
    cursor.execute("SELECT desimper.calculer_vigilance_pente(-1)")
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "error"


def test_vigilance_coef_concentration(initialized_database: psycopg.Connection):
    """Compute the concentration coefficient vigilance point of a storage surface,
    with the results of the rain method."""
    cursor = initialized_database.cursor()
    ids = creer_variante_avec_stockage(cursor)
    # Variant expected in the vigilance points of the surfaces
    variante = ids["variante"]

    # Cc = 3 (see the input data above): no point
    assert points_vigilance(cursor, ids["stockage"]) == []

    # Second asphalt surface of 30 x 10 = 300 m² after the first one, and "bassin d'apport"
    # extended over both: A = 600 + 150 = 750 m², Cc = 750 / 150 = 5 > 4
    cursor.execute(
        """
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage)
        VALUES
            (1, %s, 0, ST_Multi(ST_MakeEnvelope(45, 0, 75, 10, 2154)), 'CHA', 'EN', false)
        """,
        (ids["variante"],),
    )
    cursor.execute(
        """
        UPDATE desimper.bassins_apport
        SET geom = ST_Multi(ST_MakeEnvelope(15, 0, 75, 10, 2154))
        WHERE id = %s
        """,
        (ids["bassin"],),
    )
    # Expected point: Cc = 5, in the variant of the storage surface
    point_cc = ("COEF_CONCENTRATION", Decimal("5.00"), True, variante)
    assert points_vigilance(cursor, ids["stockage"]) == [point_cc]

    # Computing the results again keeps a single point
    cursor.execute("SELECT desimper.compute_storage_height(%s)", (ids["stockage"],))
    assert points_vigilance(cursor, ids["stockage"]) == [point_cc]

    # Without "bassin d'apport", the results are removed, and so is the point
    cursor.execute("DELETE FROM desimper.bassins_apport WHERE id = %s", (ids["bassin"],))
    assert resultats_pluie(cursor, ids["stockage"]) == []
    assert points_vigilance(cursor, ids["stockage"]) == []


def point_bv_ouvrage(cursor: psycopg.Cursor, id_surface: int) -> list[tuple[Any, ...]]:
    """Return (valeur, point inside the surface, variant) of the BV_OUVRAGE points of a surface.

    Only this type is read: moving the storage surface or adding a "bassin d'apport externe"
    may also change the other points (concentration coefficient), tested elsewhere.
    """
    return [point[1:] for point in points_vigilance(cursor, id_surface) if point[0] == "BV_OUVRAGE"]


def valeur_bv_ouvrage(cursor: psycopg.Cursor, id_surface: int, variante: int) -> float:
    """Check that the storage surface has a single BV_OUVRAGE point, inside it and in its variant,
    and return its value (share of the "bassins d'apport" not draining into it, in %).

    The value is only approximate: the real watershed and the D8 cells may include a column
    of pixels touched by the edges of the polygons (see check_bassin_automatique()).
    """
    points = point_bv_ouvrage(cursor, id_surface)
    assert len(points) == 1
    valeur, dans_ouvrage, variante_point = points[0]
    assert dans_ouvrage is True
    assert variante_point == variante
    return float(valeur)


def nb_bassins_apport_automatiques(cursor: psycopg.Cursor, id_surface: int) -> int:
    """Return the number of automatic "bassins d'apport" recorded for a surface (0 or 1)."""
    cursor.execute(
        "SELECT count(*) FROM desimper.bassins_apport_automatique WHERE fk_id_surface = %s",
        (id_surface,),
    )
    (nombre,) = fetch_one(cursor)
    return nombre


def check_bassin_apport_automatique(
    cursor: psycopg.Cursor,
    id_surface: int,
    variante: int,
    xmax: int,
    ymin: int = 0,
    ymax: int = 10,
):
    """Check that the storage surface (xmin ymin, xmax ymax) has a single automatic
    "bassin d'apport", in its variant, and that it is its real watershed.

    With the synthetic D8, everything flows to the east: the real watershed is the band of the
    rows of the storage surface, from the west edge of the D8 data (-150) to the storage surface,
    included. The cells on the south and east edges may be included by ST_Clip, as the storage
    surface is aligned on the grid (see check_bassin_automatique()).
    """
    cursor.execute(
        """
        SELECT
            fk_id_variante,
            ST_Covers(geom, ST_MakeEnvelope(-150, %(ymin)s, %(xmax)s, %(ymax)s, 2154)),
            ST_Covers(ST_MakeEnvelope(-150, %(ymin)s - 1, %(xmax)s + 1, %(ymax)s, 2154), geom),
            surface_m = round(ST_Area(geom)::numeric, 2)
        FROM desimper.bassins_apport_automatique
        WHERE fk_id_surface = %(surface)s
        """,
        {"surface": id_surface, "xmax": xmax, "ymin": ymin, "ymax": ymax},
    )
    assert cursor.fetchall() == [(variante, True, True, True)]


def test_vigilance_bv_ouvrage(initialized_database: psycopg.Connection):
    """Compute the vigilance point of a storage surface whose "bassins d'apport" do not follow
    the current topography (D8 flow directions), with the default method 'bassin_versant'
    (real watershed of the storage surface) used by the triggers."""
    cursor = initialized_database.cursor()
    # Storage surface 0 0 - 15 10, "bassin d'apport" 15 0 - 45 10, east of it
    ids = creer_variante_avec_stockage(cursor)
    # Variant expected in the vigilance points of the surfaces
    variante = ids["variante"]

    # No D8 flow directions: no point, and no error
    assert point_bv_ouvrage(cursor, ids["stockage"]) == []
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "success"
    assert retour["message"] == "Pas de directions d'écoulement D8"
    # ... and no automatic "bassin d'apport"
    assert nb_bassins_apport_automatiques(cursor, ids["stockage"]) == 0

    # Synthetic D8: everything flows to the east. The "bassin d'apport", east of the storage
    # surface, flows away from it: the water of the whole "bassin d'apport" leaves it
    load_hydro_data(cursor)
    cursor.execute(
        """
        SELECT DISTINCT e.cible
        FROM desimper.hydro_echanges_surfaces(
            ARRAY['ouvrage', 'bassin'],
            ARRAY[ST_MakeEnvelope(0, 0, 15, 10, 2154), ST_MakeEnvelope(15, 0, 45, 10, 2154)]
        ) AS e
        WHERE e.source = 'bassin'
        """
    )
    assert cursor.fetchall() == [("extérieur",)]

    # Default method: the real watershed of the storage surface is the band west of it,
    # the "bassin d'apport" east of it is (almost) entirely outside
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(%s)", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["methode"] == "bassin_versant"
    assert retour["vigilance"] is True
    assert valeur_bv_ouvrage(cursor, ids["stockage"], variante) == pytest.approx(100, abs=5)
    # The real watershed is recorded as the automatic "bassin d'apport" of the storage surface
    check_bassin_apport_automatique(cursor, ids["stockage"], variante, xmax=15)

    # Method 'echanges' (hydro_echanges_surfaces()): same conclusion on this case
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(%s, 'echanges')", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["methode"] == "echanges"
    assert retour["vigilance"] is True
    assert valeur_bv_ouvrage(cursor, ids["stockage"], variante) == pytest.approx(100, abs=5)

    # Unknown method: error, and the current point is kept
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(%s, 'autre')", (ids["stockage"],))
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "error"
    assert len(point_bv_ouvrage(cursor, ids["stockage"])) == 1
    check_bassin_apport_automatique(cursor, ids["stockage"], variante, xmax=15)

    # Storage surface moved east of the "bassin d'apport" (trigger on surfaces_projet):
    # all its water reaches the storage surface, the point is removed
    cursor.execute(
        """
        UPDATE desimper.surfaces_projet
        SET geom = ST_Multi(ST_MakeEnvelope(45, 0, 60, 10, 2154))
        WHERE id = %s
        """,
        (ids["stockage"],),
    )
    assert point_bv_ouvrage(cursor, ids["stockage"]) == []
    # Its automatic "bassin d'apport" is recomputed with it
    check_bassin_apport_automatique(cursor, ids["stockage"], variante, xmax=60)

    # "Bassin d'apport externe" of the same area east of the project (0 0 - 100 100),
    # flowing away from the storage surface (trigger on bassins_apport_externes):
    # about half of the "bassins d'apport" leaves it, above the 20 % threshold
    cursor.execute(
        """
        INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom, surface_m)
        VALUES (%s, 'EN', ST_Multi(ST_MakeEnvelope(100, 0, 130, 10, 2154)), 0)
        RETURNING id
        """,
        (ids["stockage"],),
    )
    (id_bassin_externe,) = fetch_one(cursor)
    assert valeur_bv_ouvrage(cursor, ids["stockage"], variante) == pytest.approx(50, abs=5)

    # The triggers on the "bassins d'apport" reuse the recorded automatic "bassin d'apport"
    # rather than recomputing it. To prove it, it is replaced by a marker covering the
    # external "bassin d'apport": with this marker, the external one drains into the storage
    # surface, whereas it flows away from it in the real watershed.
    cursor.execute(
        """
        UPDATE desimper.bassins_apport_automatique
        SET geom = ST_Multi(ST_MakeEnvelope(-150, 0, 130, 10, 2154))
        WHERE fk_id_surface = %s
        """,
        (ids["stockage"],),
    )

    # Without the internal "bassin d'apport" (trigger on bassins_apport): only the external one
    # remains, inside the marker, so no point, and the marker is kept
    cursor.execute("DELETE FROM desimper.bassins_apport WHERE id = %s", (ids["bassin"],))
    assert point_bv_ouvrage(cursor, ids["stockage"]) == []
    cursor.execute(
        """
        SELECT ST_Equals(geom, ST_MakeEnvelope(-150, 0, 130, 10, 2154))
        FROM desimper.bassins_apport_automatique
        WHERE fk_id_surface = %s
        """,
        (ids["stockage"],),
    )
    assert fetch_one(cursor) == (True,)

    # A call with the default parameters recomputes the real watershed: the external
    # "bassin d'apport" flows away from the storage surface
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(%s)", (ids["stockage"],))
    check_bassin_apport_automatique(cursor, ids["stockage"], variante, xmax=60)
    assert valeur_bv_ouvrage(cursor, ids["stockage"], variante) == pytest.approx(100, abs=5)

    # Without any "bassin d'apport": no point, but the automatic "bassin d'apport" is kept,
    # as a guide to draw new ones
    cursor.execute("DELETE FROM desimper.bassins_apport_externes WHERE id = %s", (id_bassin_externe,))
    assert point_bv_ouvrage(cursor, ids["stockage"]) == []
    check_bassin_apport_automatique(cursor, ids["stockage"], variante, xmax=60)

    # The asphalt surface is not a storage surface: no point
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(%s)", (ids["enrobe"],))
    (retour,) = fetch_one(cursor)
    assert retour["message"] == "La surface n'est pas une surface de stockage"
    assert point_bv_ouvrage(cursor, ids["enrobe"]) == []
    assert nb_bassins_apport_automatiques(cursor, ids["enrobe"]) == 0

    # Unknown surface
    cursor.execute("SELECT desimper.calculer_vigilance_bv_ouvrage(-1)")
    (retour,) = fetch_one(cursor)
    assert retour["status"] == "error"

    # The storage surface is not a storage surface anymore (trigger on surfaces_projet):
    # its automatic "bassin d'apport" is removed
    cursor.execute(
        "UPDATE desimper.surfaces_projet SET est_stockage = false WHERE id = %s",
        (ids["stockage"],),
    )
    assert nb_bassins_apport_automatiques(cursor, ids["stockage"]) == 0


def test_bassin_apport_automatique(initialized_database: psycopg.Connection):
    """Record the automatic "bassin d'apport" (real watershed) of the storage surfaces,
    even without drawn "bassins d'apport", and remove it with its storage surface."""
    cursor = initialized_database.cursor()
    # Storage surface 0 0 - 15 10, created before the D8 flow directions are loaded
    ids = creer_variante_avec_stockage(cursor)
    variante = ids["variante"]
    load_hydro_data(cursor)
    assert nb_bassins_apport_automatiques(cursor, ids["stockage"]) == 0

    # A trigger on the "bassins d'apport" reuses the recorded automatic "bassin d'apport":
    # as there is none yet (D8 loaded after the storage surface), it is computed
    cursor.execute(
        """
        INSERT INTO desimper.bassins_apport_externes (fk_id_surface, fk_revetements, geom, surface_m)
        VALUES (%s, 'EN', ST_Multi(ST_MakeEnvelope(100, 0, 130, 10, 2154)), 0)
        """,
        (ids["stockage"],),
    )
    check_bassin_apport_automatique(cursor, ids["stockage"], variante, xmax=15)

    # New storage surface without any "bassin d'apport" (trigger on surfaces_projet):
    # its automatic "bassin d'apport" is computed at once, as a guide to draw them
    cursor.execute(
        """
        INSERT INTO desimper.surfaces_projet
            (fk_id_projet, fk_id_variante, surface_m, geom, fk_usages_surface, fk_revetements, est_stockage)
        VALUES
            (1, %s, 0, ST_Multi(ST_MakeEnvelope(60, 20, 75, 30, 2154)), 'PLA', 'EV', true)
        RETURNING id
        """,
        (variante,),
    )
    (id_nouveau_stockage,) = fetch_one(cursor)
    check_bassin_apport_automatique(cursor, id_nouveau_stockage, variante, xmax=75, ymin=20, ymax=30)

    # Deleting the storage surface deletes its automatic "bassin d'apport" (ON DELETE CASCADE)
    cursor.execute("DELETE FROM desimper.surfaces_projet WHERE id = %s", (id_nouveau_stockage,))
    assert nb_bassins_apport_automatiques(cursor, id_nouveau_stockage) == 0
