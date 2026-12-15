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

    INSERT INTO desimper.hydro_d8_raster (rast)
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

HYDRO_TABLES = "desimper.hydro_grille, desimper.hydro_d8_raster, desimper.hydro_noeuds"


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
