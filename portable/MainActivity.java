package dev.ripple.portable;

import android.Manifest;
import android.app.*;
import android.content.*;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.net.Uri;
import android.os.*;
import android.text.InputType;
import android.util.Base64;
import android.view.*;
import android.webkit.*;
import android.widget.*;
import java.io.*;
import java.util.*;

public final class MainActivity extends Activity {
    // Virtual origin for the packaged files. No server runs on port 7357.
    static final String SITE="http://localhost:7357";
    static final String LOCAL="http://127.0.0.1:8787";
    static final int PICK=1, PERMISSIONS=2, SAVE=3;
    WebView web;
    SharedPreferences prefs;
    PermissionRequest pending;
    ValueCallback<Uri[]> picker;
    ByteArrayOutputStream document;
    String filename;
    boolean saving;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        prefs=getSharedPreferences("ripple",MODE_PRIVATE);
        AlertService.channels(this);
        web=new WebView(this);
        web.addJavascriptInterface(new AlertBridge(),"RippleAlerts");
        web.setBackgroundColor(Color.rgb(246,247,252));
        web.setOnApplyWindowInsetsListener((v,i)->{
            v.setPadding(i.getSystemWindowInsetLeft(),i.getSystemWindowInsetTop(),
                         i.getSystemWindowInsetRight(),i.getSystemWindowInsetBottom());
            return i.consumeSystemWindowInsets();
        });
        setContentView(web);
        WebSettings settings=web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(false);
        settings.setMediaPlaybackRequiresUserGesture(false);
        web.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView view,WebResourceRequest request) {
                return true;
            }
            @Override public WebResourceResponse shouldInterceptRequest(WebView view,WebResourceRequest request) {
                Uri u=request.getUrl();
                if (!local(u)) return request.isForMainFrame()?missing():null;
                String path=u.getPath();
                if (path==null || !path.startsWith("/") || path.contains("..") || path.contains("\\")) return missing();
                if (path.equals("/")) path="/index.html";
                String type=MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                    path.substring(path.lastIndexOf('.')+1).toLowerCase(Locale.US));
                if (path.endsWith(".js") || path.endsWith(".mjs")) type="application/javascript";
                if (path.endsWith(".wasm")) type="application/wasm";
                if (path.endsWith(".html")) type="text/html";
                if (type==null) type="application/octet-stream";
                try {
                    InputStream stream=getAssets().open(path.substring(1));
                    return new WebResourceResponse(type,type.startsWith("text/")?"UTF-8":null,
                        200,"OK",Collections.singletonMap("Cache-Control","no-store"),stream);
                } catch (IOException e) { return missing(); }
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onShowFileChooser(WebView view,ValueCallback<Uri[]> result,
                    FileChooserParams params) {
                if (picker!=null || !trusted()) return false;
                Intent pick=new Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("*/*");
                picker=result;
                try { startActivityForResult(pick,PICK); }
                catch (ActivityNotFoundException e) { picker=null; result.onReceiveValue(null); }
                return true;
            }
            @Override public void onPermissionRequest(PermissionRequest r) {
                if (pending!=null || !trusted() || !local(r.getOrigin())) { r.deny(); return; }
                List<String> ask=new ArrayList<>();
                for (String res:r.getResources()) {
                    String p;
                    if (PermissionRequest.RESOURCE_VIDEO_CAPTURE.equals(res)) p=Manifest.permission.CAMERA;
                    else if (PermissionRequest.RESOURCE_AUDIO_CAPTURE.equals(res)) p=Manifest.permission.RECORD_AUDIO;
                    else { r.deny(); return; }
                    if (checkSelfPermission(p)!=PackageManager.PERMISSION_GRANTED) ask.add(p);
                }
                if (ask.isEmpty()) r.grant(r.getResources());
                else {
                    pending=r;
                    requestPermissions(ask.toArray(new String[0]),PERMISSIONS);
                }
            }
            @Override public void onPermissionRequestCanceled(PermissionRequest r) {
                if (r==pending) pending=null;
            }
            @Override public boolean onJsPrompt(WebView v,String url,String action,String value,JsPromptResult result) {
                if (!local(Uri.parse(url)) || !trusted() || saving) { result.cancel(); return true; }
                try {
                    if ("ripple:begin".equals(action)) {
                        filename=value.replaceAll("[\\\\/\\p{Cntrl}]","_");
                        document=new ByteArrayOutputStream();
                    } else if ("ripple:part".equals(action) && document!=null && value.length()<=65536) {
                        byte[] part=Base64.decode(value,Base64.NO_WRAP);
                        if (document.size()+part.length>15*1024*1024) throw new IllegalArgumentException();
                        document.write(part,0,part.length);
                    } else if ("ripple:save".equals(action) && document!=null) {
                        startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE).setType("application/octet-stream")
                            .putExtra(Intent.EXTRA_TITLE,filename),SAVE);
                        saving=true;
                    } else throw new IllegalArgumentException();
                    result.confirm("ok");
                } catch (RuntimeException e) { document=null; result.cancel(); notifyUser("Could not save document."); }
                return true;
            }
        });
        if (!prefs.contains("server")) configure();
        else load(prefs.getString("server",LOCAL));
    }

    static boolean local(Uri uri) {
        return "http".equals(uri.getScheme()) && "localhost".equals(uri.getHost()) && uri.getPort()==7357;
    }
    boolean trusted() { return web.getUrl()!=null && local(Uri.parse(web.getUrl())); }
    static WebResourceResponse missing() {
        return new WebResourceResponse("text/plain","UTF-8",404,"Not Found",null,new ByteArrayInputStream(new byte[0]));
    }
    void load(String endpoint) { online=false; stopAlerts(); web.loadUrl(SITE+"/?server="+Uri.encode(endpoint)); }
    void configure() {
        EditText input=new EditText(this);
        input.setSingleLine();
        input.setInputType(InputType.TYPE_CLASS_TEXT|InputType.TYPE_TEXT_VARIATION_URI);
        input.setText(prefs.getString("server",LOCAL));
        input.selectAll();
        AlertDialog d=new AlertDialog.Builder(this).setTitle("Connect to Ripple")
            .setMessage("Use the default for USB testing with adb reverse tcp:8787 tcp:8787, or enter your trusted HTTPS API URL. Press Back to change servers.")
            .setView(input).setPositiveButton("Connect",null)
            .setNegativeButton("Cancel",(dialog,which)->{if (!prefs.contains("server")) finish();})
            .setOnCancelListener(dialog->{if (!prefs.contains("server")) finish();}).create();
        d.show();
        d.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v->{
            String endpoint=input.getText().toString().trim().replaceAll("/+$","");
            Uri u=Uri.parse(endpoint);
            if (!endpoint.equals(LOCAL) && (!"https".equals(u.getScheme()) || u.getHost()==null
                || u.getUserInfo()!=null || u.getQuery()!=null || u.getFragment()!=null
                || endpoint.contains("\\") || endpoint.matches(".*\\s.*"))) {
                input.setError("Use an HTTPS API address or "+LOCAL); return;
            }
            prefs.edit().putString("server",endpoint).apply();
            d.dismiss();
            load(endpoint);
        });
    }
    static final int ALERT_PERMISSION=4;
    boolean visible, online, running, prompting;
    int messages;
    public final class AlertBridge {
        @JavascriptInterface public void event(String type) {
            runOnUiThread(()->{
                if (!isDestroyed() && !isFinishing() && trusted() && type!=null) alertEvent(type);
            });
        }
    }
    void alertEvent(String type) {
        NotificationManager manager=AlertService.manager(this);
        switch (type) {
            case "stop":
                online=false;
                stopAlerts();
                return;
            case "offline":
            case "online":
                online=type.equals("online");
                if (!online) manager.cancel(AlertService.RING);
                if (running) manager.notify(AlertService.STATUS,AlertService.status(this,online));
                else syncAlerts();
                return;
            case "dismiss":
                manager.cancel(AlertService.RING);
                return;
        }
        if (!running || !online || visible || !manager.areNotificationsEnabled()) return;
        switch (type) {
            case "message":
                messages++;
                manager.notify(AlertService.MESSAGE,AlertService.build(this,AlertService.MESSAGES,
                    messages==1?"New message":messages+" new messages","Open Ripple to read")
                    .setCategory(Notification.CATEGORY_MESSAGE).setNumber(messages).build());
                break;
            case "video":
            case "voice":
                manager.notify(AlertService.RING,AlertService.build(this,AlertService.CALLS,
                    "Incoming "+type+" call","Tap to answer or decline in Ripple")
                    .setCategory(Notification.CATEGORY_CALL).setTimeoutAfter(30000).build());
                break;
            case "missed":
                manager.notify(AlertService.MISSED,AlertService.build(this,AlertService.CALLS,
                    "Missed call","Open Ripple to see your call history")
                    .setCategory(Notification.CATEGORY_MISSED_CALL).build());
                break;
        }
    }
    void stopAlerts() {
        running=false;
        stopService(new Intent(this,AlertService.class));
        clearAlerts();
    }
    void clearAlerts() {
        messages=0;
        NotificationManager manager=AlertService.manager(this);
        manager.cancel(AlertService.MESSAGE);
        manager.cancel(AlertService.RING);
        manager.cancel(AlertService.MISSED);
    }
    void chooseAlerts() {
        if (prompting) return;
        prompting=true;
        new AlertDialog.Builder(this).setTitle("Background notifications")
            .setMessage("Get alerts for messages and calls while Ripple is minimized. A connection notification stays visible. Exit stops alerts.")
            .setPositiveButton("Enable",(d,w)->{
                prefs.edit().putBoolean("alerts",true).apply();
                if (Build.VERSION.SDK_INT>=33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},ALERT_PERMISSION);
                } else if (!AlertService.manager(this).areNotificationsEnabled()) {
                    startActivity(new Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(android.provider.Settings.EXTRA_APP_PACKAGE,getPackageName()));
                } else syncAlerts();
            })
            .setNegativeButton("Disable",(d,w)->{
                prefs.edit().putBoolean("alerts",false).apply();
                stopAlerts();
            })
            .setOnDismissListener(d->prompting=false).show();
    }
    void syncAlerts() {
        if (!visible || !online) return;
        if (!prefs.contains("alerts")) { chooseAlerts(); return; }
        if (!prefs.getBoolean("alerts",false) || !AlertService.manager(this).areNotificationsEnabled()) {
            if (running) stopAlerts();
            return;
        }
        if (!running) {
            try {
                startForegroundService(new Intent(this,AlertService.class).putExtra("online",true));
                running=true;
            } catch (RuntimeException e) { notifyUser("Android could not start background notifications."); }
        }
    }
    @Override protected void onResume() {
        super.onResume();
        visible=true;
        clearAlerts();
        syncAlerts();
    }
    @Override protected void onPause() {
        visible=false;
        super.onPause();
    }
    @Override public void onBackPressed() {
        new AlertDialog.Builder(this).setTitle("Ripple")
            .setItems(new String[]{"Resume","Notifications","Change server","Exit"},(d,which)->{
                if (which==1) chooseAlerts();
                if (which==2) configure();
                if (which==3) finish();
            }).show();
    }
    @Override public void onRequestPermissionsResult(int code,String[] names,int[] grants) {
        super.onRequestPermissionsResult(code,names,grants);
        if (code==ALERT_PERMISSION) {
            if (grants.length>0 && grants[0]==PackageManager.PERMISSION_GRANTED) syncAlerts();
            else {
                prefs.edit().putBoolean("alerts",false).apply();
                notifyUser("Notifications off. Use Back → Notifications to enable.");
            }
            return;
        }
        if (code!=PERMISSIONS || pending==null) return;
        PermissionRequest request=pending;
        pending=null;
        boolean allowed=trusted() && grants.length>0;
        for (int result:grants) allowed&=result==PackageManager.PERMISSION_GRANTED;
        if (allowed) request.grant(request.getResources()); else request.deny();
    }
    @Override protected void onActivityResult(int code,int status,Intent data) {
        super.onActivityResult(code,status,data);
        Uri uri=status==RESULT_OK && data!=null ? data.getData():null;
        if (uri!=null && !"content".equals(uri.getScheme())) uri=null;
        if (code==PICK && picker!=null) {
            picker.onReceiveValue(uri==null ? null:new Uri[]{uri});
            picker=null;
        } else if (code==SAVE) {
            ByteArrayOutputStream copy=document;
            document=null; saving=false;
            if (uri==null || copy==null) return;
            final Uri out=uri;
            new Thread(()->{
                try (OutputStream stream=getContentResolver().openOutputStream(out)) {
                    if (stream==null) throw new IOException();
                    copy.writeTo(stream);
                } catch (Exception e) { runOnUiThread(()->notifyUser("Could not save document.")); }
            }).start();
        }
    }
    void notifyUser(String message) { Toast.makeText(this,message,Toast.LENGTH_LONG).show(); }
    @Override protected void onDestroy() {
        if (picker!=null) picker.onReceiveValue(null);
        if (pending!=null) pending.deny();
        stopAlerts();
        web.destroy();
        super.onDestroy();
    }
}
