# Room databases (WorkManager, pulled in by Google Mobile Ads) are created by reflection.
-keep class * extends androidx.room.RoomDatabase { <init>(); }
-keep class androidx.work.impl.WorkDatabase_Impl { *; }
-keep class androidx.work.** { *; }
-dontwarn androidx.work.**

# Our caller ID service is started by Android, not by our code.
-keep class com.callerid.callerid.ScreeningService { *; }
