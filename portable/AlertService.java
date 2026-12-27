package dev.ripple.portable;

import android.app.*;
import android.content.*;
import android.os.*;
import android.graphics.Color;

// The authenticated WebView owns the only socket. Keep it in the foreground
// while the user has explicitly opted into background messaging.
public final class AlertService extends Service {
    static final int STATUS=100, MESSAGE=101, RING=102, MISSED=103;
    static final String CONNECTION="connection", MESSAGES="messages", CALLS="calls";
    static NotificationManager manager(Context c) {
        return c.getSystemService(NotificationManager.class);
    }
    static void channels(Context c) {
        NotificationManager m=manager(c);
        m.createNotificationChannel(new NotificationChannel(CONNECTION,"Background connection",NotificationManager.IMPORTANCE_LOW));
        m.createNotificationChannel(new NotificationChannel(MESSAGES,"Messages and attachments",NotificationManager.IMPORTANCE_HIGH));
        m.createNotificationChannel(new NotificationChannel(CALLS,"Incoming and missed calls",NotificationManager.IMPORTANCE_HIGH));
    }
    static Notification.Builder build(Context c,String channel,String title,String detail) {
        Intent open=new Intent(c,MainActivity.class).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP|Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent tap=PendingIntent.getActivity(c,0,open,PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
        return new Notification.Builder(c,channel)
            .setSmallIcon(c.getResources().getIdentifier("notify","drawable",c.getPackageName()))
            .setColor(Color.rgb(53,71,186)).setContentTitle(title).setContentText(detail)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setContentIntent(tap).setAutoCancel(true);
    }
    static Notification status(Context c,boolean online) {
        return build(c,CONNECTION,"Ripple",online?"Listening for messages and calls":"Disconnected. Waiting to reconnect.")
            .setCategory(Notification.CATEGORY_SERVICE).setOnlyAlertOnce(true)
            .setOngoing(true).setAutoCancel(false).setShowWhen(false).build();
    }
    @Override public int onStartCommand(Intent intent,int flags,int startId) {
        startForeground(STATUS,status(this,intent!=null && intent.getBooleanExtra("online",false)));
        return START_NOT_STICKY;
    }
    @Override public IBinder onBind(Intent intent) { return null; }
    @Override public void onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE);
        super.onDestroy();
    }
}
