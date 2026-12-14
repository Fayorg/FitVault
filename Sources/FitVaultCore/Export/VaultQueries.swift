import Foundation

public enum VaultQueries {
    public static let dailyMetrics = """
    WITH RECURSIVE days(date) AS (
        SELECT ? UNION ALL SELECT date(date, '+1 day') FROM days WHERE date < ?
    )
    SELECT
        d.date,
        s.steps,
        s.total_kcal AS kcal_out,
        s.active_kcal,
        n.kcal AS kcal_in,
        n.protein_g,
        n.carbs_g,
        n.fat_g,
        w.weight_kg,
        w.avg7_kg AS weight_avg7_kg,
        s.resting_hr,
        s.stress_avg,
        s.body_battery_max,
        s.body_battery_min,
        ROUND(sl.duration_s / 3600.0, 2) AS sleep_h,
        sl.score AS sleep_score,
        h.last_night_avg_ms AS hrv_ms,
        h.status AS hrv_status,
        s.intensity_minutes_moderate AS moderate_min,
        s.intensity_minutes_vigorous AS vigorous_min,
        (SELECT GROUP_CONCAT(a.type_key, ',') FROM activity a WHERE a.date = d.date) AS activities,
        (SELECT ROUND(SUM(a.duration_s) / 60.0, 1) FROM activity a WHERE a.date = d.date) AS training_min
    FROM days d
    LEFT JOIN daily_summary s ON s.date = d.date
    LEFT JOIN sleep sl ON sl.date = d.date
    LEFT JOIN hrv h ON h.date = d.date
    LEFT JOIN v_weight_daily w ON w.date = d.date
    LEFT JOIN v_nutrition_daily n ON n.date = d.date
    ORDER BY d.date
    """

    public static let weeks = """
    SELECT * FROM v_week
    WHERE week_start BETWEEN date(?, '-6 days', 'weekday 1') AND date(?, '-6 days', 'weekday 1')
    ORDER BY week_start
    """
}
