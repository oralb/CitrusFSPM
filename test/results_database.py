"""Regression checks for clock alignment and atomic replacement, using tiny artificial streams."""
import csv
import hashlib
import importlib.util
import sqlite3
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("result_writer",ROOT/"tools/results_database.py")
writer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(writer)


class ResultContract(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.run = Path(temporary.name)
        self.database = self.run/"results.sqlite"
        self.start = "2016-05-12T05:00:00"
        self.end = "2016-05-12T06:00:00"
        self.csv("clock_hourly",["interval_start_kst","interval_end_kst","time_h","organ_count","fruit_count"],
                 [[self.start,self.end,120,1,0]])
        self.csv("organ_hourly",["interval_start_kst","organ_id","kind","sugar_c_g"],[[self.start,51,"leaf",0]])
        self.csv("organ_frost_hourly",["timestamp_kst","kind","organ_id","temperature_C","assessment"],
                 [[self.start,"root",1,"","missing_tissue_temperature"],[self.end,"root",1,-4,"outside_accepted_clock"]])
        self.csv("canopy_fruit_surface",["timestamp_kst","fruit_id","cell_id","temperature_C"],[])
        self.csv("hourly_balance",["time_h","total_c_g"],[[119,1.2],[120,1.3]])
        (self.run/"pipeline_options.toml").write_text('light_backend_requested="auto"\nlight_backend_selected="cpu"\n')

    def csv(self, name, columns, rows):
        with (self.run/(name+".csv")).open("w",newline="") as f:
            out=csv.writer(f);out.writerow(columns);out.writerows(rows)

    def test_partial_clock_and_atomic_validation(self):
        writer.build(self.run,self.database,"STOPPED_WITH_ERROR")
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT hour_id,time_h,total_c_g FROM hourly_balance").fetchall(),[(1,120,1.3)])
            self.assertEqual(db.execute("SELECT temperature_C FROM organ_frost_hourly").fetchall(),[(None,)])
            self.assertEqual(db.execute("SELECT sugar_c_g FROM organ_hourly").fetchall(),[(0,)])
            self.assertEqual(db.execute("SELECT count(*) FROM fruit_exchange_hourly").fetchone(),(0,))
            self.assertEqual(db.execute("SELECT value FROM run_info WHERE key='status'").fetchone(),("STOPPED_WITH_ERROR",))
            self.assertEqual(db.execute("PRAGMA integrity_check").fetchone(),("ok",))
        before=hashlib.sha256(self.database.read_bytes()).digest()
        self.csv("organ_hourly",["interval_start_kst","organ_id"],[])
        with self.assertRaisesRegex(ValueError,"coverage differs"):
            writer.build(self.run,self.database,"STOPPED_WITH_ERROR")
        self.assertEqual(before,hashlib.sha256(self.database.read_bytes()).digest())

    def test_end_label_and_duplicate_organ(self):
        self.csv("canopy_fruit_surface",["timestamp_kst","fruit_id","cell_id","temperature_C"],
                 [[self.start,3,1,5],[self.end,3,1,9]])
        writer.build(self.run,self.database,"STOPPED_WITH_ERROR")
        with sqlite3.connect(self.database) as db:
            self.assertEqual(db.execute("SELECT hour_id,temperature_C FROM canopy_fruit_surface").fetchall(),[(1,9)])
        self.csv("organ_hourly",["interval_start_kst","organ_id","kind"],[[self.start,51,"leaf"]]*2)
        with self.assertRaises(sqlite3.IntegrityError):
            writer.build(self.run,self.database,"STOPPED_WITH_ERROR")


if __name__=="__main__":
    unittest.main()
